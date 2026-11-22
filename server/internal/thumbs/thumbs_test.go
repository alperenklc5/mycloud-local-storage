package thumbs

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/color"
	"image/jpeg"
	"image/png"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"mycloud/server/internal/storage"
)

func setup(t *testing.T) (*Service, *storage.Store) {
	t.Helper()
	dir := t.TempDir()
	store, err := storage.New(filepath.Join(dir, "files"))
	if err != nil {
		t.Fatal(err)
	}
	s, err := New(store, filepath.Join(dir, ".thumbs"), 2)
	if err != nil {
		t.Fatal(err)
	}
	return s, store
}

// halves makes a w×h image whose left half is red and right half blue.
func halves(w, h int) *image.RGBA {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			c := color.RGBA{255, 0, 0, 255}
			if x >= w/2 {
				c = color.RGBA{0, 0, 255, 255}
			}
			img.Set(x, y, c)
		}
	}
	return img
}

func jpegBytes(t *testing.T, img image.Image, orientation int) []byte {
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, img, &jpeg.Options{Quality: 90}); err != nil {
		t.Fatal(err)
	}
	b := buf.Bytes()
	if orientation == 0 {
		return b
	}
	// Minimal big-endian EXIF block with a single Orientation entry.
	exif := []byte("Exif\x00\x00MM\x00\x2a\x00\x00\x00\x08" +
		"\x00\x01" + // one entry
		"\x01\x12\x00\x03\x00\x00\x00\x01" + // tag 0x0112, SHORT, count 1
		string([]byte{0, byte(orientation), 0, 0}) +
		"\x00\x00\x00\x00") // no next IFD
	seg := append([]byte{0xFF, 0xE1, byte((len(exif) + 2) >> 8), byte(len(exif) + 2)}, exif...)
	return append(append([]byte{0xFF, 0xD8}, seg...), b[2:]...)
}

func decode(t *testing.T, path string) image.Image {
	f, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	img, err := jpeg.Decode(f)
	if err != nil {
		t.Fatal(err)
	}
	return img
}

func isRed(c color.Color) bool { r, g, b, _ := c.RGBA(); return r > 0xC000 && g < 0x4000 && b < 0x4000 }
func isBlue(c color.Color) bool {
	r, g, b, _ := c.RGBA()
	return b > 0xC000 && r < 0x4000 && g < 0x4000
}

func TestJPEGThumbnailAndCache(t *testing.T) {
	s, store := setup(t)
	os.WriteFile(store.Resolve("/a.jpg"), jpegBytes(t, halves(2000, 1000), 0), 0o644)

	p1, err := s.Get(context.Background(), "/a.jpg", SizeThumb)
	if err != nil {
		t.Fatal(err)
	}
	b := decode(t, p1).Bounds()
	if b.Dx() != 320 || b.Dy() != 160 {
		t.Fatalf("thumb is %dx%d, want 320x160", b.Dx(), b.Dy())
	}
	st1, _ := os.Stat(p1)
	p2, _ := s.Get(context.Background(), "/a.jpg", SizeThumb)
	st2, _ := os.Stat(p2)
	if p1 != p2 || !st1.ModTime().Equal(st2.ModTime()) {
		t.Fatal("second request should hit the cache")
	}
}

func TestSmallImageIsNotUpscaled(t *testing.T) {
	s, store := setup(t)
	os.WriteFile(store.Resolve("/k.jpg"), jpegBytes(t, halves(100, 50), 0), 0o644)
	p, err := s.Get(context.Background(), "/k.jpg", SizePreview)
	if err != nil {
		t.Fatal(err)
	}
	if b := decode(t, p).Bounds(); b.Dx() != 100 || b.Dy() != 50 {
		t.Fatalf("got %v, want 100x50", b)
	}
}

func TestEXIFRotationIsApplied(t *testing.T) {
	s, store := setup(t)
	// Phone-style: pixels stored landscape, orientation 6 = rotate 90° CW.
	os.WriteFile(store.Resolve("/tel.jpg"), jpegBytes(t, halves(800, 400), 6), 0o644)

	p, err := s.Get(context.Background(), "/tel.jpg", SizeThumb)
	if err != nil {
		t.Fatal(err)
	}
	img := decode(t, p)
	b := img.Bounds()
	if b.Dx() != 160 || b.Dy() != 320 {
		t.Fatalf("rotated thumb is %dx%d, want 160x320 (portrait)", b.Dx(), b.Dy())
	}
	// After a 90° CW turn the left (red) half ends up on top.
	if !isRed(img.At(b.Dx()/2, b.Dy()/4)) || !isBlue(img.At(b.Dx()/2, 3*b.Dy()/4)) {
		t.Fatal("rotation went the wrong way")
	}
}

func TestOrientationAllValues(t *testing.T) {
	src := halves(4, 2)
	for o := 1; o <= 8; o++ {
		out := orient(src, o)
		want := image.Pt(4, 2)
		if o >= 5 {
			want = image.Pt(2, 4)
		}
		if out.Bounds().Size() != want {
			t.Errorf("orientation %d: size %v, want %v", o, out.Bounds().Size(), want)
		}
	}
}

func TestTransparentPNG(t *testing.T) {
	s, store := setup(t)
	img := image.NewNRGBA(image.Rect(0, 0, 50, 50)) // fully transparent
	f, _ := os.Create(store.Resolve("/logo.png"))
	png.Encode(f, img)
	f.Close()
	p, err := s.Get(context.Background(), "/logo.png", SizeThumb)
	if err != nil {
		t.Fatal(err)
	}
	r, g, b, _ := decode(t, p).At(25, 25).RGBA()
	if r < 0xF000 || g < 0xF000 || b < 0xF000 {
		t.Fatal("transparent areas should become white, not black")
	}
}

func TestUnsupportedAndMissing(t *testing.T) {
	s, store := setup(t)
	os.WriteFile(store.Resolve("/notes.txt"), []byte("hi"), 0o644)
	if _, err := s.Get(context.Background(), "/notes.txt", SizeThumb); !errors.Is(err, ErrUnsupported) {
		t.Errorf("txt: got %v", err)
	}
	if _, err := s.Get(context.Background(), "/yok.jpg", SizeThumb); !errors.Is(err, storage.ErrNotFound) {
		t.Errorf("missing: got %v", err)
	}
	os.WriteFile(store.Resolve("/bos.jpg"), nil, 0o644)
	if _, err := s.Get(context.Background(), "/bos.jpg", SizeThumb); !errors.Is(err, ErrUnsupported) {
		t.Errorf("empty file: got %v, want ErrUnsupported", err)
	}
	os.WriteFile(store.Resolve("/bozuk.jpg"), []byte("not really a jpeg"), 0o644)
	if _, err := s.Get(context.Background(), "/bozuk.jpg", SizeThumb); err == nil {
		t.Error("corrupt image should fail")
	}
}

func TestVideoThumbnail(t *testing.T) {
	if _, err := exec.LookPath("ffmpeg"); err != nil {
		t.Skip("ffmpeg not installed")
	}
	s, store := setup(t)
	out := store.Resolve("/klip.mp4")
	cmd := exec.Command("ffmpeg", "-hide_banner", "-loglevel", "error", "-f", "lavfi",
		"-i", "testsrc=duration=2:size=1280x720:rate=10", "-pix_fmt", "yuv420p", out)
	if b, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("make test video: %v %s", err, b)
	}
	p, err := s.Get(context.Background(), "/klip.mp4", SizeThumb)
	if err != nil {
		t.Fatal(err)
	}
	if b := decode(t, p).Bounds(); b.Dx() != 320 || b.Dy() != 180 {
		t.Fatalf("video thumb %v, want 320x180", b)
	}
}

func TestKindOf(t *testing.T) {
	cases := map[string]Kind{"a.JPG": KindImage, "b.heic": KindImage, "c.MOV": KindVideo, "d.pdf": KindNone}
	for name, want := range cases {
		if got := KindOf(name); got != want {
			t.Errorf("KindOf(%q) = %v, want %v", name, got, want)
		}
	}
}

func TestPrewarm(t *testing.T) {
	s, store := setup(t)
	store.Mkdir("/a/b")
	for _, p := range []string{"/x.jpg", "/a/y.jpg", "/a/b/z.jpg"} {
		os.WriteFile(store.Resolve(p), jpegBytes(t, halves(64, 32), 0), 0o644)
	}
	os.WriteFile(store.Resolve("/a/notes.txt"), []byte("x"), 0o644)
	s.Prewarm(context.Background())
	for _, p := range []string{"/x.jpg", "/a/y.jpg", "/a/b/z.jpg"} {
		f, err := s.Get(context.Background(), p, SizeThumb)
		if err != nil {
			t.Fatal(err)
		}
		if st, _ := os.Stat(f); st == nil || st.Size() == 0 {
			t.Fatalf("%s not prewarmed", p)
		}
	}
}
