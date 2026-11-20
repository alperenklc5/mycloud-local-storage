package storage

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func newStore(t *testing.T) *Store {
	t.Helper()
	s, err := New(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func TestResolveCannotEscapeRoot(t *testing.T) {
	s := newStore(t)
	for _, p := range []string{"../../etc/passwd", "/../etc", "a/../../..", `..\..\windows`} {
		got := s.Resolve(p)
		rel, err := filepath.Rel(s.Root(), got)
		if err != nil || rel == ".." || filepath.IsAbs(rel) || len(rel) >= 2 && rel[:2] == ".." {
			t.Errorf("Resolve(%q) = %q escapes root %q", p, got, s.Root())
		}
	}
}

func TestListSortsFoldersFirstAndHidesDotfiles(t *testing.T) {
	s := newStore(t)
	os.WriteFile(filepath.Join(s.Root(), "b.txt"), []byte("hi"), 0o644)
	os.WriteFile(filepath.Join(s.Root(), "A.txt"), []byte("hello"), 0o644)
	os.WriteFile(filepath.Join(s.Root(), ".secret"), nil, 0o644)
	os.Mkdir(filepath.Join(s.Root(), "zeta"), 0o755)

	entries, err := s.List("/")
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, e := range entries {
		names = append(names, e.Name)
	}
	want := []string{"zeta", "A.txt", "b.txt"}
	if len(names) != len(want) {
		t.Fatalf("got %v, want %v", names, want)
	}
	for i := range want {
		if names[i] != want[i] {
			t.Fatalf("got %v, want %v", names, want)
		}
	}
	if entries[1].Size != 5 || entries[1].Path != "/A.txt" {
		t.Errorf("unexpected entry %+v", entries[1])
	}
}

func TestListMissingFolder(t *testing.T) {
	if _, err := newStore(t).List("/nope"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("got %v, want ErrNotFound", err)
	}
}

func TestDeleteRootRefused(t *testing.T) {
	s := newStore(t)
	for _, p := range []string{"/", "", "..", "/a/.."} {
		if err := s.Delete(p); !errors.Is(err, ErrInvalid) {
			t.Errorf("Delete(%q) = %v, want ErrInvalid", p, err)
		}
	}
	if _, err := os.Stat(s.Root()); err != nil {
		t.Fatal("root was deleted")
	}
}

func TestMove(t *testing.T) {
	s := newStore(t)
	s.Mkdir("/a/inner")
	os.WriteFile(s.Resolve("/f.txt"), []byte("x"), 0o644)
	os.WriteFile(s.Resolve("/g.txt"), []byte("y"), 0o644)

	if err := s.Move("/f.txt", "/a/f.txt"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(s.Resolve("/a/f.txt")); err != nil {
		t.Fatal("file not moved")
	}
	if err := s.Move("/g.txt", "/a/f.txt"); !errors.Is(err, ErrExists) {
		t.Errorf("overwrite: got %v, want ErrExists", err)
	}
	if err := s.Move("/a", "/a/inner/a"); !errors.Is(err, ErrInvalid) {
		t.Errorf("move into itself: got %v, want ErrInvalid", err)
	}
}

func TestUniquePath(t *testing.T) {
	dir := t.TempDir()
	if got := UniquePath(dir, "photo.jpg"); got != filepath.Join(dir, "photo.jpg") {
		t.Fatalf("got %q", got)
	}
	os.WriteFile(filepath.Join(dir, "photo.jpg"), nil, 0o644)
	os.WriteFile(filepath.Join(dir, "photo (1).jpg"), nil, 0o644)
	if got := UniquePath(dir, "photo.jpg"); got != filepath.Join(dir, "photo (2).jpg") {
		t.Fatalf("got %q", got)
	}
}

func TestSafeName(t *testing.T) {
	ok := map[string]string{"a.jpg": "a.jpg", "dir/b.jpg": "b.jpg", `C:\x\c.png`: "c.png"}
	for in, want := range ok {
		if got, err := SafeName(in); err != nil || got != want {
			t.Errorf("SafeName(%q) = %q, %v", in, got, err)
		}
	}
	for _, bad := range []string{"", ".", "..", "/", "  "} {
		if _, err := SafeName(bad); err == nil {
			t.Errorf("SafeName(%q) should fail", bad)
		}
	}
}
