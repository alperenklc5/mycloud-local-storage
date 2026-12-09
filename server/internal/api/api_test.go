package api

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"mycloud/server/internal/storage"
	"mycloud/server/internal/thumbs"
	"mycloud/server/internal/upload"
)

const token = "test-token"

type env struct {
	srv   *httptest.Server
	store *storage.Store
	dir   string
}

func setup(t *testing.T) *env {
	t.Helper()
	dir := t.TempDir()
	store, err := storage.New(filepath.Join(dir, "files"))
	if err != nil {
		t.Fatal(err)
	}
	up, err := upload.New(filepath.Join(dir, ".uploads"), store, 1<<30)
	if err != nil {
		t.Fatal(err)
	}
	th, err := thumbs.New(store, filepath.Join(dir, ".thumbs"), 2)
	if err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(New(store, up, th, token, "test-id"))
	t.Cleanup(srv.Close)
	return &env{srv: srv, store: store, dir: dir}
}

func (e *env) do(t *testing.T, method, path string, body io.Reader, headers map[string]string) *http.Response {
	t.Helper()
	req, _ := http.NewRequest(method, e.srv.URL+path, body)
	req.Header.Set("Authorization", "Bearer "+token)
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func meta(kv ...string) string {
	var parts []string
	for i := 0; i < len(kv); i += 2 {
		parts = append(parts, kv[i]+" "+base64.StdEncoding.EncodeToString([]byte(kv[i+1])))
	}
	return strings.Join(parts, ",")
}

func TestAuthRequired(t *testing.T) {
	e := setup(t)
	resp, _ := http.Get(e.srv.URL + "/api/files")
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("no token: got %d", resp.StatusCode)
	}
	resp, _ = http.Get(e.srv.URL + "/api/health")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("health should be public, got %d", resp.StatusCode)
	}
}

func TestFolderAndListing(t *testing.T) {
	e := setup(t)
	resp := e.do(t, "POST", "/api/folders", strings.NewReader(`{"path":"/Fotoğraflar/2024"}`), nil)
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("mkdir: %d", resp.StatusCode)
	}
	resp = e.do(t, "GET", "/api/files?path=/Fotoğraflar", nil, nil)
	var out struct {
		Path    string
		Entries []storage.Entry
	}
	json.NewDecoder(resp.Body).Decode(&out)
	if len(out.Entries) != 1 || out.Entries[0].Name != "2024" || !out.Entries[0].IsDir {
		t.Fatalf("unexpected listing %+v", out)
	}
}

// The core scenario: an upload is interrupted half-way and resumed.
func TestResumableUpload(t *testing.T) {
	e := setup(t)
	data := bytes.Repeat([]byte("0123456789"), 100_000) // 1 MB

	resp := e.do(t, "POST", "/api/uploads", nil, map[string]string{
		"Tus-Resumable":   "1.0.0",
		"Upload-Length":   strconv.Itoa(len(data)),
		"Upload-Metadata": meta("filename", "tatil.mp4", "dir", "/Videolar"),
	})
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("create: %d", resp.StatusCode)
	}
	loc := resp.Header.Get("Location")
	if !strings.HasPrefix(loc, "/api/uploads/") {
		t.Fatalf("bad Location %q", loc)
	}

	patch := func(offset int, chunk []byte) *http.Response {
		return e.do(t, "PATCH", loc, bytes.NewReader(chunk), map[string]string{
			"Tus-Resumable": "1.0.0",
			"Content-Type":  "application/offset+octet-stream",
			"Upload-Offset": strconv.Itoa(offset),
		})
	}

	// First 400 KB arrive, then the "connection drops".
	resp = patch(0, data[:400_000])
	if resp.StatusCode != http.StatusNoContent || resp.Header.Get("Upload-Offset") != "400000" {
		t.Fatalf("patch 1: %d offset=%s", resp.StatusCode, resp.Header.Get("Upload-Offset"))
	}

	// Client comes back and asks where to continue.
	resp = e.do(t, "HEAD", loc, nil, map[string]string{"Tus-Resumable": "1.0.0"})
	if got := resp.Header.Get("Upload-Offset"); got != "400000" {
		t.Fatalf("HEAD offset = %q, want 400000", got)
	}

	// Sending from a wrong offset is rejected, nothing is corrupted.
	if resp = patch(0, data[:10]); resp.StatusCode != http.StatusConflict {
		t.Fatalf("wrong offset: got %d, want 409", resp.StatusCode)
	}

	resp = patch(400_000, data[400_000:])
	if resp.StatusCode != http.StatusNoContent || resp.Header.Get("Upload-Offset") != strconv.Itoa(len(data)) {
		t.Fatalf("patch 2: %d", resp.StatusCode)
	}

	got, err := os.ReadFile(e.store.Resolve("/Videolar/tatil.mp4"))
	if err != nil || !bytes.Equal(got, data) {
		t.Fatalf("final file wrong (err=%v, %d bytes)", err, len(got))
	}

	// A HEAD after completion still reports the full size, so a client that
	// missed the last response does not upload again.
	resp = e.do(t, "HEAD", loc, nil, nil)
	if resp.Header.Get("Upload-Offset") != strconv.Itoa(len(data)) {
		t.Fatalf("HEAD after done: %q", resp.Header.Get("Upload-Offset"))
	}
	entries, _ := os.ReadDir(filepath.Join(e.dir, ".uploads"))
	for _, en := range entries {
		if strings.HasSuffix(en.Name(), ".bin") {
			t.Errorf("leftover partial file %s", en.Name())
		}
	}
}

func TestUploadSameNameGetsSuffix(t *testing.T) {
	e := setup(t)
	for i := 0; i < 2; i++ {
		resp := e.do(t, "POST", "/api/uploads", strings.NewReader("abc"), map[string]string{
			"Upload-Length":   "3",
			"Upload-Metadata": meta("filename", "a.jpg"),
			"Content-Type":    "application/offset+octet-stream", // creation-with-upload
		})
		if resp.StatusCode != http.StatusCreated || resp.Header.Get("Upload-Offset") != "3" {
			t.Fatalf("upload %d: %d offset=%s", i, resp.StatusCode, resp.Header.Get("Upload-Offset"))
		}
	}
	for _, name := range []string{"/a.jpg", "/a (1).jpg"} {
		if _, err := os.Stat(e.store.Resolve(name)); err != nil {
			t.Errorf("%s missing", name)
		}
	}
}

func TestUploadRejectsPathTricks(t *testing.T) {
	e := setup(t)
	resp := e.do(t, "POST", "/api/uploads", strings.NewReader("x"), map[string]string{
		"Upload-Length":   "1",
		"Upload-Metadata": meta("filename", "../../evil.sh", "dir", "../../.."),
		"Content-Type":    "application/offset+octet-stream",
	})
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("create: %d", resp.StatusCode)
	}
	if _, err := os.Stat(e.store.Resolve("/evil.sh")); err != nil {
		t.Fatal("file should land inside the root as /evil.sh")
	}
	if _, err := os.Stat(filepath.Join(e.dir, "evil.sh")); err == nil {
		t.Fatal("file escaped the storage root")
	}
}

func TestDownloadSupportsRange(t *testing.T) {
	e := setup(t)
	os.WriteFile(e.store.Resolve("/notlar.txt"), []byte("merhaba dünya"), 0o644)
	resp := e.do(t, "GET", "/api/download?path=/notlar.txt", nil, map[string]string{"Range": "bytes=0-6"})
	body, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusPartialContent || string(body) != "merhaba" {
		t.Fatalf("got %d %q", resp.StatusCode, body)
	}
}

func TestDeleteAndMove(t *testing.T) {
	e := setup(t)
	os.WriteFile(e.store.Resolve("/a.txt"), []byte("1"), 0o644)
	resp := e.do(t, "POST", "/api/files/move", strings.NewReader(`{"from":"/a.txt","to":"/b.txt"}`), nil)
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("move: %d", resp.StatusCode)
	}
	resp = e.do(t, "DELETE", "/api/files?path=/b.txt", nil, nil)
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("delete: %d", resp.StatusCode)
	}
	resp = e.do(t, "DELETE", "/api/files?path=/", nil, nil)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("delete root: got %d, want 400", resp.StatusCode)
	}
}

func TestThumbEndpoint(t *testing.T) {
	e := setup(t)
	img := image.NewRGBA(image.Rect(0, 0, 600, 400))
	f, _ := os.Create(e.store.Resolve("/foto.png"))
	png.Encode(f, img)
	f.Close()
	os.WriteFile(e.store.Resolve("/not.txt"), []byte("x"), 0o644)

	resp := e.do(t, "GET", "/api/thumb?path=/foto.png", nil, nil)
	if resp.StatusCode != 200 || resp.Header.Get("Content-Type") != "image/jpeg" {
		t.Fatalf("thumb: %d %s", resp.StatusCode, resp.Header.Get("Content-Type"))
	}
	resp = e.do(t, "GET", "/api/thumb?path=/foto.png&size=preview", nil, nil)
	if resp.StatusCode != 200 {
		t.Fatalf("preview: %d", resp.StatusCode)
	}
	if resp = e.do(t, "GET", "/api/thumb?path=/not.txt", nil, nil); resp.StatusCode != 415 {
		t.Fatalf("txt: got %d, want 415", resp.StatusCode)
	}
	if resp = e.do(t, "GET", "/api/thumb?path=/yok.png", nil, nil); resp.StatusCode != 404 {
		t.Fatalf("missing: got %d, want 404", resp.StatusCode)
	}
}

func TestCopyAndHideEndpoints(t *testing.T) {
	e := setup(t)
	e.store.Mkdir("/Hedef")
	os.WriteFile(e.store.Resolve("/a.txt"), []byte("1"), 0o644)

	resp := e.do(t, "POST", "/api/files/copy", strings.NewReader(`{"from":"/a.txt","toDir":"/Hedef"}`), nil)
	var out struct{ Path string }
	json.NewDecoder(resp.Body).Decode(&out)
	if resp.StatusCode != 201 || out.Path != "/Hedef/a.txt" {
		t.Fatalf("copy: %d %q", resp.StatusCode, out.Path)
	}

	resp = e.do(t, "POST", "/api/files/hide", strings.NewReader(`{"path":"/Hedef","hidden":true}`), nil)
	json.NewDecoder(resp.Body).Decode(&out)
	if resp.StatusCode != 200 || out.Path != "/.Hedef" {
		t.Fatalf("hide: %d %q", resp.StatusCode, out.Path)
	}
	var list struct{ Entries []storage.Entry }
	json.NewDecoder(e.do(t, "GET", "/api/files?path=/", nil, nil).Body).Decode(&list)
	if len(list.Entries) != 1 {
		t.Fatalf("hidden folder listed: %+v", list.Entries)
	}
	json.NewDecoder(e.do(t, "GET", "/api/files?path=/&hidden=1", nil, nil).Body).Decode(&list)
	if len(list.Entries) != 2 {
		t.Fatalf("hidden=1 should include it: %+v", list.Entries)
	}
}

func TestHealthIDAndInfo(t *testing.T) {
	e := setup(t)
	resp, _ := http.Get(e.srv.URL + "/api/health")
	var h struct {
		OK bool
		ID string
	}
	json.NewDecoder(resp.Body).Decode(&h)
	if !h.OK || h.ID != "test-id" {
		t.Fatalf("health: %+v", h)
	}

	if resp, _ := http.Get(e.srv.URL + "/api/info"); resp.StatusCode != 401 {
		t.Fatalf("info must need the token, got %d", resp.StatusCode)
	}
	var info struct {
		ID   string
		URLs []string
	}
	json.NewDecoder(e.do(t, "GET", "/api/info", nil, nil).Body).Decode(&info)
	if info.ID != "test-id" {
		t.Fatalf("info id: %q", info.ID)
	}
	_, port, _ := strings.Cut(strings.TrimPrefix(e.srv.URL, "http://"), ":")
	for _, u := range info.URLs {
		if !strings.HasSuffix(u, ":"+port) || strings.Contains(u, "127.0.0.1") {
			t.Errorf("bad url %q", u)
		}
	}
}
