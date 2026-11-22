package storage

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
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

	entries, err := s.List("/", false)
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
	if _, err := newStore(t).List("/nope", false); !errors.Is(err, ErrNotFound) {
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

func TestHiddenEntries(t *testing.T) {
	s := newStore(t)
	s.Mkdir("/Gizli Klasör")
	os.WriteFile(s.Resolve("/foto.jpg"), []byte("x"), 0o644)

	p, err := s.SetHidden("/Gizli Klasör", true)
	if err != nil || p != "/.Gizli Klasör" {
		t.Fatalf("hide: %q %v", p, err)
	}
	visible, _ := s.List("/", false)
	if len(visible) != 1 || visible[0].Name != "foto.jpg" {
		t.Fatalf("hidden folder still listed: %+v", visible)
	}
	all, _ := s.List("/", true)
	if len(all) != 2 || !all[0].Hidden || all[0].Path != "/.Gizli Klasör" {
		t.Fatalf("include hidden: %+v", all)
	}
	// Hiding twice is a no-op, showing restores the name.
	if p, _ := s.SetHidden("/.Gizli Klasör", true); p != "/.Gizli Klasör" {
		t.Fatalf("hide again: %q", p)
	}
	if p, err := s.SetHidden("/.Gizli Klasör", false); err != nil || p != "/Gizli Klasör" {
		t.Fatalf("unhide: %q %v", p, err)
	}
	if _, err := s.SetHidden("/", true); !errors.Is(err, ErrInvalid) {
		t.Fatal("hiding root must fail")
	}
}

func TestCopy(t *testing.T) {
	s := newStore(t)
	s.Mkdir("/A/alt")
	s.Mkdir("/B")
	os.WriteFile(s.Resolve("/A/alt/f.txt"), []byte("içerik"), 0o644)
	os.WriteFile(s.Resolve("/x.txt"), []byte("1"), 0o644)

	p, err := s.Copy("/A", "/B")
	if err != nil || p != "/B/A" {
		t.Fatalf("copy folder: %q %v", p, err)
	}
	if b, _ := os.ReadFile(s.Resolve("/B/A/alt/f.txt")); string(b) != "içerik" {
		t.Fatal("folder contents not copied")
	}
	// Copying into the same folder makes "x (1).txt".
	if p, _ := s.Copy("/x.txt", "/"); p != "/x (1).txt" {
		t.Fatalf("duplicate copy: %q", p)
	}
	if _, err := s.Copy("/A", "/A/alt"); !errors.Is(err, ErrInvalid) {
		t.Fatal("copying a folder into itself must fail")
	}
	if _, err := s.Copy("/yok", "/B"); !errors.Is(err, ErrNotFound) {
		t.Fatal("missing source")
	}
	if _, err := s.Copy("/x.txt", "/yok"); !errors.Is(err, ErrNotFound) {
		t.Fatal("missing target folder")
	}
}

func TestLegacyHiddenList(t *testing.T) {
	s := newStore(t)
	list := filepath.Join(t.TempDir(), "hidden.json")
	os.WriteFile(list, []byte(`["Özel","xxx ","a/b"]`), 0o644)
	s.UseLegacyHidden(list)
	for _, d := range []string{"/Özel/iç", "/xxx ", "/a/b", "/Açık"} {
		s.Mkdir(d)
	}

	names := func(p string, hidden bool) []string {
		es, _ := s.List(p, hidden)
		var out []string
		for _, e := range es {
			out = append(out, e.Name)
		}
		return out
	}
	if got := names("/", false); len(got) != 2 || got[0] != "a" || got[1] != "Açık" {
		t.Fatalf("legacy hidden entries leaked: %v", got)
	}
	if got := names("/a", false); len(got) != 0 {
		t.Fatalf("nested legacy entry leaked: %v", got)
	}
	if got := names("/", true); len(got) != 4 {
		t.Fatalf("hidden=1 should list all: %v", got)
	}

	// Moving a hidden folder keeps it hidden.
	if err := s.Move("/Özel", "/Açık/Özel"); err != nil {
		t.Fatal(err)
	}
	if got := names("/Açık", false); len(got) != 0 {
		t.Fatalf("moved hidden folder became visible: %v", got)
	}
	b, _ := os.ReadFile(list)
	if !strings.Contains(string(b), "Açık/Özel") {
		t.Fatalf("list not updated after move: %s", b)
	}

	// Unhiding removes it from the list; deleting cleans up too.
	if p, err := s.SetHidden("/xxx ", false); err != nil || p != "/xxx " {
		t.Fatalf("unhide legacy: %q %v", p, err)
	}
	if err := s.Delete("/a/b"); err != nil {
		t.Fatal(err)
	}
	b, _ = os.ReadFile(list)
	if string(b) != `["Açık/Özel"]` {
		t.Fatalf("list after unhide+delete: %s", b)
	}
}

func TestTree(t *testing.T) {
	s := newStore(t)
	s.Mkdir("/Yedek/DCIM/Camera")
	os.WriteFile(s.Resolve("/Yedek/DCIM/Camera/a.jpg"), []byte("123"), 0o644)
	os.WriteFile(s.Resolve("/Yedek/.gizli.jpg"), []byte("1"), 0o644)
	os.WriteFile(s.Resolve("/disarida.jpg"), []byte("1"), 0o644)

	files, err := s.Tree("/Yedek")
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]int64{}
	for _, f := range files {
		got[f.Path] = f.Size
	}
	if len(got) != 2 || got["/Yedek/DCIM/Camera/a.jpg"] != 3 || got["/Yedek/.gizli.jpg"] != 1 {
		t.Fatalf("tree: %v", got)
	}
	if files, err := s.Tree("/Yok"); err != nil || len(files) != 0 {
		t.Fatalf("missing folder: %v %v", files, err)
	}
}
