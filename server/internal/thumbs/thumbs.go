// Package thumbs makes small JPEG previews of photos and videos and caches
// them on disk. Photos are decoded in Go; videos (and photo formats Go
// cannot read, such as HEIC) go through ffmpeg. Work is limited to a couple
// of jobs at a time so an old machine is never flooded.
package thumbs

import (
	"context"
	"crypto/sha1"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	"image/draw"
	_ "image/gif"
	"image/jpeg"
	_ "image/png"
	"io/fs"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	xdraw "golang.org/x/image/draw"
	_ "golang.org/x/image/webp"

	"mycloud/server/internal/storage"
)

var ErrUnsupported = errors.New("no preview for this file type")

// Sizes clients may ask for: grid thumbnails and full-screen previews.
const (
	SizeThumb   = 320
	SizePreview = 1920
)

type Kind int

const (
	KindNone Kind = iota
	KindImage
	KindVideo
)

var (
	imageExts = map[string]bool{".jpg": true, ".jpeg": true, ".png": true, ".gif": true, ".webp": true}
	ffImgExts = map[string]bool{".heic": true, ".heif": true, ".bmp": true, ".tif": true, ".tiff": true}
	videoExts = map[string]bool{".mp4": true, ".mov": true, ".mkv": true, ".webm": true, ".avi": true, ".m4v": true, ".3gp": true}
)

func KindOf(name string) Kind {
	ext := strings.ToLower(filepath.Ext(name))
	switch {
	case imageExts[ext] || ffImgExts[ext]:
		return KindImage
	case videoExts[ext]:
		return KindVideo
	}
	return KindNone
}

type Service struct {
	store    *storage.Store
	cacheDir string
	ffmpeg   string // empty when ffmpeg is not installed
	sem      chan struct{}

	mu       sync.Mutex
	inflight map[string]*call
}

type call struct {
	done chan struct{}
	err  error
}

func New(store *storage.Store, cacheDir string, workers int) (*Service, error) {
	if err := os.MkdirAll(cacheDir, 0o755); err != nil {
		return nil, err
	}
	ff, _ := exec.LookPath("ffmpeg")
	if ff == "" {
		slog.Warn("ffmpeg not found: video and HEIC previews are disabled")
	}
	return &Service{
		store:    store,
		cacheDir: cacheDir,
		ffmpeg:   ff,
		sem:      make(chan struct{}, max(1, workers)),
		inflight: map[string]*call{},
	}, nil
}

// Get returns the path of a cached JPEG preview for clientPath, making it
// first if needed. Concurrent requests for the same preview share one job.
func (s *Service) Get(ctx context.Context, clientPath string, size int) (string, error) {
	src := s.store.Resolve(clientPath)
	st, err := os.Stat(src)
	if err != nil || st.IsDir() {
		return "", storage.ErrNotFound
	}
	if st.Size() == 0 {
		return "", ErrUnsupported // e.g. empty ".trashed-*" files from Android backups
	}
	kind := KindOf(src)
	needsFFmpeg := kind == KindVideo || ffImgExts[strings.ToLower(filepath.Ext(src))]
	if kind == KindNone || (needsFFmpeg && s.ffmpeg == "") {
		return "", ErrUnsupported
	}

	// The key includes size and mtime, so an edited file gets a new preview.
	h := sha1.Sum([]byte(fmt.Sprintf("%s|%d|%d|%d", storage.Clean(clientPath), st.Size(), st.ModTime().UnixNano(), size)))
	key := hex.EncodeToString(h[:])
	out := filepath.Join(s.cacheDir, key[:2], key+".jpg")
	if _, err := os.Stat(out); err == nil {
		return out, nil
	}

	s.mu.Lock()
	if c, ok := s.inflight[key]; ok {
		s.mu.Unlock()
		select {
		case <-c.done:
			return out, c.err
		case <-ctx.Done():
			return "", ctx.Err()
		}
	}
	c := &call{done: make(chan struct{})}
	s.inflight[key] = c
	s.mu.Unlock()

	c.err = s.generate(src, out, kind, size)
	s.mu.Lock()
	delete(s.inflight, key)
	s.mu.Unlock()
	close(c.done)
	return out, c.err
}

// Warm makes the grid thumbnail in the background, e.g. right after upload.
func (s *Service) Warm(clientPath string) {
	if KindOf(clientPath) == KindNone {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		if _, err := s.Get(ctx, clientPath, SizeThumb); err != nil && !errors.Is(err, ErrUnsupported) {
			slog.Warn("thumbnail", "path", clientPath, "err", err)
		}
	}()
}

// Prewarm makes grid thumbnails for every photo and video under the root,
// one at a time, so browsing a folder for the first time is instant.
// Running one job at a time leaves the other worker free for requests from
// the app. Files that already have a thumbnail are skipped quickly.
func (s *Service) Prewarm(ctx context.Context) {
	start := time.Now()
	var made, failed, seen int
	root := s.store.Root()
	filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err != nil || d.IsDir() || KindOf(p) == KindNone {
			return nil
		}
		seen++
		rel, _ := filepath.Rel(root, p)
		client := storage.Clean(filepath.ToSlash(rel))
		before := time.Now()
		if _, err := s.Get(ctx, client, SizeThumb); err != nil {
			if !errors.Is(err, ErrUnsupported) && ctx.Err() == nil {
				failed++
				if failed <= 100 {
					slog.Warn("thumbnail prewarm failed", "path", client, "err", err)
				}
			}
		} else if time.Since(before) > 50*time.Millisecond {
			made++
		}
		if seen%200 == 0 {
			slog.Info("thumbnail prewarm", "checked", seen, "made", made, "failed", failed)
		}
		return nil
	})
	slog.Info("thumbnail prewarm done", "checked", seen, "made", made, "failed", failed,
		"took", time.Since(start).Round(time.Second))
}

func (s *Service) generate(src, out string, kind Kind, size int) error {
	s.sem <- struct{}{}
	defer func() { <-s.sem }()

	if err := os.MkdirAll(filepath.Dir(out), 0o755); err != nil {
		return err
	}
	tmp := out + ".tmp"
	defer os.Remove(tmp)

	var err error
	if kind == KindImage && imageExts[strings.ToLower(filepath.Ext(src))] {
		err = s.fromImage(src, tmp, size)
	} else {
		err = s.fromFFmpeg(src, tmp, kind, size)
	}
	if err != nil {
		return err
	}
	return os.Rename(tmp, out)
}

func (s *Service) fromImage(src, dst string, size int) error {
	f, err := os.Open(src)
	if err != nil {
		return err
	}
	defer f.Close()

	orientation := 1
	if ext := strings.ToLower(filepath.Ext(src)); ext == ".jpg" || ext == ".jpeg" {
		orientation = jpegOrientation(f)
		if _, err := f.Seek(0, 0); err != nil {
			return err
		}
	}
	img, _, err := image.Decode(f)
	if err != nil {
		return fmt.Errorf("decode: %w", err)
	}

	b := img.Bounds()
	w, h := fit(b.Dx(), b.Dy(), size, orientation >= 5)
	small := image.NewRGBA(image.Rect(0, 0, w, h))
	// White background so transparent PNGs don't turn black in JPEG.
	draw.Draw(small, small.Bounds(), image.White, image.Point{}, draw.Src)
	// Both kernels widen with the scale factor, so large reductions don't
	// alias; bilinear is cheaper and good enough for small grid tiles.
	scaler := xdraw.Scaler(xdraw.CatmullRom)
	if size <= SizeThumb {
		scaler = xdraw.BiLinear
	}
	scaler.Scale(small, small.Bounds(), img, b, xdraw.Over, nil)
	small = orient(small, orientation)
	return writeJPEG(dst, small, size)
}

// fit returns the target size inside a size×size box, never upscaling.
// When rotated is true the image will be turned 90°, so the box applies to
// the swapped dimensions.
func fit(w, h, size int, rotated bool) (int, int) {
	if rotated {
		w, h = h, w
	}
	scale := min(1.0, float64(size)/float64(max(w, h)))
	nw, nh := max(1, int(float64(w)*scale+0.5)), max(1, int(float64(h)*scale+0.5))
	if rotated {
		nw, nh = nh, nw
	}
	return nw, nh
}

func writeJPEG(dst string, img image.Image, size int) error {
	q := 80
	if size <= SizeThumb {
		q = 72
	}
	f, err := os.Create(dst)
	if err != nil {
		return err
	}
	if err := jpeg.Encode(f, img, &jpeg.Options{Quality: q}); err != nil {
		f.Close()
		return err
	}
	return f.Close()
}

func (s *Service) fromFFmpeg(src, dst string, kind Kind, size int) error {
	scale := fmt.Sprintf("scale='min(%d,iw)':'min(%d,ih)':force_original_aspect_ratio=decrease", size, size)
	run := func(seek string) error {
		ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
		defer cancel()
		args := []string{"-hide_banner", "-loglevel", "error", "-y"}
		if seek != "" {
			args = append(args, "-ss", seek)
		}
		args = append(args, "-i", src, "-frames:v", "1", "-vf", scale, "-q:v", "4", "-f", "image2", "-c:v", "mjpeg", dst)
		cmd := exec.CommandContext(ctx, s.ffmpeg, args...)
		if outp, err := cmd.CombinedOutput(); err != nil {
			return fmt.Errorf("ffmpeg: %v: %s", err, strings.TrimSpace(string(outp)))
		}
		if st, err := os.Stat(dst); err != nil || st.Size() == 0 {
			return errors.New("ffmpeg produced no frame")
		}
		return nil
	}
	if kind == KindVideo {
		// A frame one second in is usually more telling than a black first frame.
		if err := run("1"); err == nil {
			return nil
		}
	}
	return run("")
}
