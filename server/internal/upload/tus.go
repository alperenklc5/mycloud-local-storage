// Package upload implements the core of the tus 1.0 resumable upload
// protocol (https://tus.io) plus the creation and termination extensions.
//
// A client creates an upload with POST, then sends the bytes with one or
// more PATCH requests. If the connection drops, it asks for the current
// offset with HEAD and continues from there, so nothing is sent twice.
// Partial data lives in <dir>/<id>.bin; the upload's metadata in <id>.json.
package upload

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"mycloud/server/internal/storage"
)

const tusVersion = "1.0.0"

type Info struct {
	ID        string    `json:"id"`
	Length    int64     `json:"length"`
	Filename  string    `json:"filename"`
	Dir       string    `json:"dir"`
	CreatedAt time.Time `json:"createdAt"`
	Done      bool      `json:"done"`
	FinalPath string    `json:"finalPath,omitempty"` // client path of the finished file
}

type Handler struct {
	dir     string
	store   *storage.Store
	maxSize int64

	// OnComplete runs after a file is moved into place (e.g. to queue a
	// thumbnail). It receives the client path and the on-disk path.
	OnComplete func(clientPath, diskPath string)

	mu     sync.Mutex
	active map[string]bool
}

func New(dir string, store *storage.Store, maxSize int64) (*Handler, error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, err
	}
	return &Handler{dir: dir, store: store, maxSize: maxSize, active: map[string]bool{}}, nil
}

func (h *Handler) Options(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Tus-Resumable", tusVersion)
	w.Header().Set("Tus-Version", tusVersion)
	w.Header().Set("Tus-Extension", "creation,creation-with-upload,termination")
	w.Header().Set("Tus-Max-Size", strconv.FormatInt(h.maxSize, 10))
	w.WriteHeader(http.StatusNoContent)
}

// Create handles POST. Required header: Upload-Length.
// Upload-Metadata must carry "filename"; "dir" is optional (default "/").
// A body sent along with the POST is treated as the first chunk.
func (h *Handler) Create(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Tus-Resumable", tusVersion)
	length, err := strconv.ParseInt(r.Header.Get("Upload-Length"), 10, 64)
	if err != nil || length < 0 {
		http.Error(w, "missing or invalid Upload-Length", http.StatusBadRequest)
		return
	}
	if length > h.maxSize {
		http.Error(w, "upload too large", http.StatusRequestEntityTooLarge)
		return
	}
	meta := ParseMetadata(r.Header.Get("Upload-Metadata"))
	name, err := storage.SafeName(meta["filename"])
	if err != nil {
		http.Error(w, "missing or invalid filename metadata", http.StatusBadRequest)
		return
	}
	info := &Info{
		ID:        newID(),
		Length:    length,
		Filename:  name,
		Dir:       storage.Clean(meta["dir"]),
		CreatedAt: time.Now().UTC(),
	}
	if err := os.WriteFile(h.binPath(info.ID), nil, 0o644); err != nil {
		h.fail(w, "create upload", err)
		return
	}
	if err := h.saveInfo(info); err != nil {
		h.fail(w, "create upload", err)
		return
	}
	w.Header().Set("Location", strings.TrimSuffix(r.URL.Path, "/")+"/"+info.ID)

	offset := int64(0)
	if length == 0 {
		if err := h.finish(info); err != nil {
			h.fail(w, "finish upload", err)
			return
		}
	} else if r.Header.Get("Content-Type") == "application/offset+octet-stream" {
		h.lock(info.ID)
		offset, err = h.appendBody(info, 0, r.Body)
		h.unlock(info.ID)
		if err != nil {
			h.fail(w, "write upload", err)
			return
		}
	}
	w.Header().Set("Upload-Offset", strconv.FormatInt(offset, 10))
	w.WriteHeader(http.StatusCreated)
}

func (h *Handler) Head(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Tus-Resumable", tusVersion)
	w.Header().Set("Cache-Control", "no-store")
	info, offset, err := h.state(r.PathValue("id"))
	if err != nil {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	w.Header().Set("Upload-Offset", strconv.FormatInt(offset, 10))
	w.Header().Set("Upload-Length", strconv.FormatInt(info.Length, 10))
	w.WriteHeader(http.StatusOK)
}

func (h *Handler) Patch(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Tus-Resumable", tusVersion)
	if r.Header.Get("Content-Type") != "application/offset+octet-stream" {
		http.Error(w, "content type must be application/offset+octet-stream", http.StatusUnsupportedMediaType)
		return
	}
	id := r.PathValue("id")
	if !h.lock(id) {
		http.Error(w, "upload is busy", http.StatusLocked)
		return
	}
	defer h.unlock(id)

	info, current, err := h.state(id)
	if err != nil {
		http.Error(w, "upload not found", http.StatusNotFound)
		return
	}
	offset, err := strconv.ParseInt(r.Header.Get("Upload-Offset"), 10, 64)
	if err != nil || offset != current {
		w.Header().Set("Upload-Offset", strconv.FormatInt(current, 10))
		http.Error(w, "offset mismatch", http.StatusConflict)
		return
	}
	if info.Done {
		w.Header().Set("Upload-Offset", strconv.FormatInt(info.Length, 10))
		w.WriteHeader(http.StatusNoContent)
		return
	}
	newOffset, err := h.appendBody(info, current, r.Body)
	if err != nil {
		h.fail(w, "write upload", err)
		return
	}
	w.Header().Set("Upload-Offset", strconv.FormatInt(newOffset, 10))
	w.WriteHeader(http.StatusNoContent)
}

func (h *Handler) Delete(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Tus-Resumable", tusVersion)
	id := r.PathValue("id")
	if !h.lock(id) {
		http.Error(w, "upload is busy", http.StatusLocked)
		return
	}
	defer h.unlock(id)
	if _, err := h.loadInfo(id); err != nil {
		http.Error(w, "upload not found", http.StatusNotFound)
		return
	}
	h.remove(id)
	w.WriteHeader(http.StatusNoContent)
}

// Cleanup removes uploads (finished or abandoned) created before maxAge ago.
func (h *Handler) Cleanup(maxAge time.Duration) {
	entries, err := os.ReadDir(h.dir)
	if err != nil {
		return
	}
	cutoff := time.Now().Add(-maxAge)
	for _, e := range entries {
		id, ok := strings.CutSuffix(e.Name(), ".json")
		if !ok {
			continue
		}
		info, err := h.loadInfo(id)
		if err != nil || info.CreatedAt.Before(cutoff) {
			if h.lock(id) {
				h.remove(id)
				h.unlock(id)
			}
		}
	}
}

// appendBody writes the request body after `offset` (never past Length) and
// finishes the upload when the last byte arrives. Bytes received before a
// client disconnect are kept so the next PATCH can resume after them.
func (h *Handler) appendBody(info *Info, offset int64, body io.Reader) (int64, error) {
	f, err := os.OpenFile(h.binPath(info.ID), os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return offset, err
	}
	n, copyErr := io.Copy(f, io.LimitReader(body, info.Length-offset))
	if err := f.Close(); err != nil {
		return offset, err
	}
	offset += n
	if copyErr != nil {
		// Usually the client went away; what we got is safely on disk.
		slog.Debug("upload interrupted", "id", info.ID, "offset", offset, "err", copyErr)
	}
	if offset == info.Length {
		if err := h.finish(info); err != nil {
			return offset, err
		}
	}
	return offset, nil
}

func (h *Handler) finish(info *Info) error {
	dir := h.store.Resolve(info.Dir)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	dst := storage.UniquePath(dir, info.Filename)
	if err := storage.MoveFile(h.binPath(info.ID), dst); err != nil {
		return err
	}
	rel, _ := filepath.Rel(h.store.Root(), dst)
	info.Done = true
	info.FinalPath = storage.Clean(filepath.ToSlash(rel))
	if err := h.saveInfo(info); err != nil {
		return err
	}
	if h.OnComplete != nil {
		h.OnComplete(info.FinalPath, dst)
	}
	return nil
}

// state returns the upload's info and how many bytes the server has.
func (h *Handler) state(id string) (*Info, int64, error) {
	info, err := h.loadInfo(id)
	if err != nil {
		return nil, 0, err
	}
	if info.Done {
		return info, info.Length, nil
	}
	st, err := os.Stat(h.binPath(id))
	if err != nil {
		return nil, 0, err
	}
	return info, st.Size(), nil
}

func (h *Handler) lock(id string) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.active[id] {
		return false
	}
	h.active[id] = true
	return true
}

func (h *Handler) unlock(id string) {
	h.mu.Lock()
	delete(h.active, id)
	h.mu.Unlock()
}

func (h *Handler) remove(id string) {
	os.Remove(h.binPath(id))
	os.Remove(h.infoPath(id))
}

func (h *Handler) loadInfo(id string) (*Info, error) {
	if !validID(id) {
		return nil, os.ErrNotExist
	}
	b, err := os.ReadFile(h.infoPath(id))
	if err != nil {
		return nil, err
	}
	var info Info
	if err := json.Unmarshal(b, &info); err != nil {
		return nil, err
	}
	return &info, nil
}

func (h *Handler) saveInfo(info *Info) error {
	b, err := json.Marshal(info)
	if err != nil {
		return err
	}
	tmp := h.infoPath(info.ID) + ".tmp"
	if err := os.WriteFile(tmp, b, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, h.infoPath(info.ID))
}

func (h *Handler) binPath(id string) string  { return filepath.Join(h.dir, id+".bin") }
func (h *Handler) infoPath(id string) string { return filepath.Join(h.dir, id+".json") }

func (h *Handler) fail(w http.ResponseWriter, op string, err error) {
	slog.Error(op, "err", err)
	http.Error(w, "internal error", http.StatusInternalServerError)
}

func newID() string {
	b := make([]byte, 16)
	rand.Read(b)
	return hex.EncodeToString(b)
}

func validID(id string) bool {
	if len(id) != 32 {
		return false
	}
	_, err := hex.DecodeString(id)
	return err == nil
}

// ParseMetadata decodes the tus Upload-Metadata header:
// "key base64value,key2 base64value2".
func ParseMetadata(header string) map[string]string {
	out := map[string]string{}
	for _, pair := range strings.Split(header, ",") {
		key, val, _ := strings.Cut(strings.TrimSpace(pair), " ")
		if key == "" {
			continue
		}
		decoded, err := base64.StdEncoding.DecodeString(val)
		if err != nil {
			continue
		}
		out[key] = string(decoded)
	}
	return out
}
