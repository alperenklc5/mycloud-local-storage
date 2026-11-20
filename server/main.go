// Command mycloud is the MyCloud v2 server: a single binary that serves the
// file API for the desktop and mobile apps.
//
// Configuration (environment variables):
//
//	MYCLOUD_ADDR        listen address            (default ":8080")
//	MYCLOUD_DATA        data directory            (default "./data")
//	MYCLOUD_TOKEN       API token; empty = no auth (only for local testing)
//	MYCLOUD_MAX_UPLOAD  max upload size in bytes  (default 50 GiB)
package main

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"syscall"
	"time"

	"mycloud/server/internal/api"
	"mycloud/server/internal/storage"
	"mycloud/server/internal/upload"
)

func main() {
	addr := env("MYCLOUD_ADDR", ":8080")
	dataDir := env("MYCLOUD_DATA", "./data")
	token := os.Getenv("MYCLOUD_TOKEN")
	maxUpload, err := strconv.ParseInt(env("MYCLOUD_MAX_UPLOAD", strconv.FormatInt(50<<30, 10)), 10, 64)
	if err != nil {
		fatal("invalid MYCLOUD_MAX_UPLOAD", err)
	}

	store, err := storage.New(filepath.Join(dataDir, "files"))
	if err != nil {
		fatal("open storage", err)
	}
	uploads, err := upload.New(filepath.Join(dataDir, ".uploads"), store, maxUpload)
	if err != nil {
		fatal("open upload dir", err)
	}
	uploads.OnComplete = func(clientPath, _ string) {
		slog.Info("upload complete", "path", clientPath)
	}

	if token == "" {
		slog.Warn("MYCLOUD_TOKEN is empty: the API is open to anyone who can reach it")
	}

	srv := &http.Server{
		Addr:              addr,
		Handler:           api.New(store, uploads, token),
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       2 * time.Minute,
		// No Read/WriteTimeout: large uploads and downloads can take hours.
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	go func() {
		uploads.Cleanup(7 * 24 * time.Hour)
		t := time.NewTicker(time.Hour)
		defer t.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				uploads.Cleanup(7 * 24 * time.Hour)
			}
		}
	}()

	go func() {
		slog.Info("mycloud listening", "addr", addr, "data", store.Root())
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			fatal("listen", err)
		}
	}()

	<-ctx.Done()
	slog.Info("shutting down")
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	srv.Shutdown(shutdownCtx)
}

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func fatal(msg string, err error) {
	slog.Error(msg, "err", err)
	os.Exit(1)
}
