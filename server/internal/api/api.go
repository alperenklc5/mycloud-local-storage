// Package api wires the HTTP routes. All routes live under /api and,
// when a token is configured, require "Authorization: Bearer <token>".
package api

import (
	"crypto/subtle"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"time"

	"mycloud/server/internal/storage"
	"mycloud/server/internal/thumbs"
	"mycloud/server/internal/upload"
)

type Server struct {
	store   *storage.Store
	uploads *upload.Handler
	thumbs  *thumbs.Service
	token   string
}

func New(store *storage.Store, uploads *upload.Handler, th *thumbs.Service, token string) http.Handler {
	s := &Server{store: store, uploads: uploads, thumbs: th, token: token}
	mux := http.NewServeMux()

	mux.HandleFunc("GET /api/health", s.health)

	mux.HandleFunc("GET /api/files", s.list)
	mux.HandleFunc("DELETE /api/files", s.delete)
	mux.HandleFunc("POST /api/files/move", s.move)
	mux.HandleFunc("GET /api/files/tree", s.tree)
	mux.HandleFunc("POST /api/files/copy", s.copy)
	mux.HandleFunc("POST /api/files/hide", s.hide)
	mux.HandleFunc("POST /api/folders", s.mkdir)
	mux.HandleFunc("GET /api/download", s.download)
	mux.HandleFunc("GET /api/thumb", s.thumb)

	mux.HandleFunc("OPTIONS /api/uploads", uploads.Options)
	mux.HandleFunc("POST /api/uploads", uploads.Create)
	mux.HandleFunc("HEAD /api/uploads/{id}", uploads.Head)
	mux.HandleFunc("PATCH /api/uploads/{id}", uploads.Patch)
	mux.HandleFunc("DELETE /api/uploads/{id}", uploads.Delete)

	return logRequests(s.auth(mux))
}

func (s *Server) auth(next http.Handler) http.Handler {
	if s.token == "" {
		return next
	}
	want := []byte("Bearer " + s.token)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/health" {
			next.ServeHTTP(w, r)
			return
		}
		got := []byte(r.Header.Get("Authorization"))
		if subtle.ConstantTimeCompare(got, want) != 1 {
			writeError(w, http.StatusUnauthorized, "unauthorized")
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) health(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "version": 2})
}

func (s *Server) list(w http.ResponseWriter, r *http.Request) {
	p := r.URL.Query().Get("path")
	entries, err := s.store.List(p, r.URL.Query().Get("hidden") == "1")
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"path": storage.Clean(p), "entries": entries})
}

func (s *Server) delete(w http.ResponseWriter, r *http.Request) {
	if err := s.store.Delete(r.URL.Query().Get("path")); err != nil {
		writeStoreError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) move(w http.ResponseWriter, r *http.Request) {
	var body struct{ From, To string }
	if !readJSON(w, r, &body) {
		return
	}
	if err := s.store.Move(body.From, body.To); err != nil {
		writeStoreError(w, err)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

// tree lists all files under a folder, for phone backup dedupe.
func (s *Server) tree(w http.ResponseWriter, r *http.Request) {
	files, err := s.store.Tree(r.URL.Query().Get("path"))
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"files": files})
}

func (s *Server) copy(w http.ResponseWriter, r *http.Request) {
	var body struct{ From, ToDir string }
	if !readJSON(w, r, &body) {
		return
	}
	p, err := s.store.Copy(body.From, body.ToDir)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]string{"path": p})
}

func (s *Server) hide(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Path   string
		Hidden bool
	}
	if !readJSON(w, r, &body) {
		return
	}
	p, err := s.store.SetHidden(body.Path, body.Hidden)
	if err != nil {
		writeStoreError(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]string{"path": p})
}

func (s *Server) mkdir(w http.ResponseWriter, r *http.Request) {
	var body struct{ Path string }
	if !readJSON(w, r, &body) {
		return
	}
	if err := s.store.Mkdir(body.Path); err != nil {
		writeStoreError(w, err)
		return
	}
	w.WriteHeader(http.StatusCreated)
}

// download streams a file and supports Range requests, so clients can
// resume interrupted downloads and seek inside videos.
func (s *Server) download(w http.ResponseWriter, r *http.Request) {
	p := r.URL.Query().Get("path")
	f, err := os.Open(s.store.Resolve(p))
	if err != nil {
		writeStoreError(w, storage.ErrNotFound)
		return
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || info.IsDir() {
		writeError(w, http.StatusBadRequest, "not a file")
		return
	}
	if r.URL.Query().Get("inline") != "1" {
		w.Header().Set("Content-Disposition", `attachment; filename*=UTF-8''`+urlEscape(info.Name()))
	}
	http.ServeContent(w, r, info.Name(), info.ModTime(), f)
}

// thumb serves a cached JPEG preview. size=thumb (grid) or size=preview
// (full screen). Previews are keyed by the file's mtime, so clients may
// cache them for as long as the file is unchanged.
func (s *Server) thumb(w http.ResponseWriter, r *http.Request) {
	size := thumbs.SizeThumb
	if r.URL.Query().Get("size") == "preview" {
		size = thumbs.SizePreview
	}
	p, err := s.thumbs.Get(r.Context(), r.URL.Query().Get("path"), size)
	switch {
	case errors.Is(err, storage.ErrNotFound):
		writeError(w, http.StatusNotFound, "not found")
		return
	case errors.Is(err, thumbs.ErrUnsupported):
		writeError(w, http.StatusUnsupportedMediaType, "no preview for this file")
		return
	case err != nil:
		slog.Warn("thumbnail failed", "path", r.URL.Query().Get("path"), "err", err)
		writeError(w, http.StatusUnprocessableEntity, "could not make a preview")
		return
	}
	w.Header().Set("Cache-Control", "private, max-age=86400")
	w.Header().Set("Content-Type", "image/jpeg")
	http.ServeFile(w, r, p)
}

func readJSON(w http.ResponseWriter, r *http.Request, v any) bool {
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	if err := json.NewDecoder(r.Body).Decode(v); err != nil {
		writeError(w, http.StatusBadRequest, "invalid JSON body")
		return false
	}
	return true
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, msg string) {
	writeJSON(w, status, map[string]string{"error": msg})
}

func writeStoreError(w http.ResponseWriter, err error) {
	switch {
	case errors.Is(err, storage.ErrNotFound):
		writeError(w, http.StatusNotFound, "not found")
	case errors.Is(err, storage.ErrExists):
		writeError(w, http.StatusConflict, "already exists")
	case errors.Is(err, storage.ErrInvalid):
		writeError(w, http.StatusBadRequest, "invalid path")
	default:
		slog.Error("storage", "err", err)
		writeError(w, http.StatusInternalServerError, "internal error")
	}
}

type statusRecorder struct {
	http.ResponseWriter
	status int
}

func (r *statusRecorder) WriteHeader(code int) {
	r.status = code
	r.ResponseWriter.WriteHeader(code)
}

// Unwrap lets http.ResponseController reach the underlying writer.
func (r *statusRecorder) Unwrap() http.ResponseWriter { return r.ResponseWriter }

func logRequests(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		rec := &statusRecorder{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(rec, r)
		slog.Info("http", "method", r.Method, "path", r.URL.Path, "status", rec.status,
			"ms", time.Since(start).Milliseconds())
	})
}
