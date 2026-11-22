// Package storage maps client-facing paths ("/photos/2024") onto a single
// root directory on disk and performs the basic file operations.
// Every client path is cleaned so it can never escape the root.
package storage

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

var (
	ErrNotFound = errors.New("not found")
	ErrExists   = errors.New("already exists")
	ErrInvalid  = errors.New("invalid path")
)

type Store struct {
	root string

	// legacyHidden is the old Node app's hidden.json: a JSON array of
	// paths relative to the root ("Photos", "a/b"). Entries listed there
	// count as hidden too, so switching apps never reveals hidden folders.
	legacyHidden string
	legacyMu     sync.Mutex
}

type Entry struct {
	Name    string    `json:"name"`
	Path    string    `json:"path"`
	IsDir   bool      `json:"isDir"`
	Size    int64     `json:"size"`
	ModTime time.Time `json:"modTime"`
	Hidden  bool      `json:"hidden,omitempty"`
}

func New(root string) (*Store, error) {
	abs, err := filepath.Abs(root)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(abs, 0o755); err != nil {
		return nil, err
	}
	return &Store{root: abs}, nil
}

func (s *Store) Root() string { return s.root }

// UseLegacyHidden makes the store honour the old app's hidden.json.
func (s *Store) UseLegacyHidden(file string) { s.legacyHidden = file }

func legacyKey(clientPath string) string {
	return strings.TrimPrefix(Clean(clientPath), "/")
}

func (s *Store) readLegacy() []string {
	if s.legacyHidden == "" {
		return nil
	}
	b, err := os.ReadFile(s.legacyHidden)
	if err != nil {
		return nil
	}
	var keys []string
	if json.Unmarshal(b, &keys) != nil {
		return nil
	}
	return keys
}

func (s *Store) writeLegacy(keys []string) error {
	b, err := json.Marshal(keys)
	if err != nil {
		return err
	}
	tmp := s.legacyHidden + ".tmp"
	if err := os.WriteFile(tmp, b, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, s.legacyHidden)
}

func (s *Store) legacySet() map[string]bool {
	m := map[string]bool{}
	for _, k := range s.readLegacy() {
		m[k] = true
	}
	return m
}

// updateLegacy rewrites legacy keys for a moved or deleted entry (and
// everything under it). newKey "" removes them.
func (s *Store) updateLegacy(oldPath, newPath string) error {
	if s.legacyHidden == "" {
		return nil
	}
	s.legacyMu.Lock()
	defer s.legacyMu.Unlock()
	keys := s.readLegacy()
	oldKey := legacyKey(oldPath)
	changed := false
	out := keys[:0]
	for _, k := range keys {
		if k == oldKey || strings.HasPrefix(k, oldKey+"/") {
			changed = true
			if newPath == "" {
				continue
			}
			k = legacyKey(newPath) + strings.TrimPrefix(k, oldKey)
		}
		out = append(out, k)
	}
	if !changed {
		return nil
	}
	return s.writeLegacy(out)
}

// Clean normalises a client path to a slash-separated absolute form
// rooted at "/". "../" segments cannot climb above "/".
func Clean(p string) string {
	return path.Clean("/" + strings.ReplaceAll(p, "\\", "/"))
}

// Resolve returns the on-disk location of a client path.
func (s *Store) Resolve(p string) string {
	return filepath.Join(s.root, filepath.FromSlash(Clean(p)))
}

// SafeName validates a single file or folder name sent by a client.
func SafeName(name string) (string, error) {
	name = strings.TrimSpace(strings.ReplaceAll(name, "\\", "/"))
	name = path.Base(name)
	if name == "" || name == "." || name == ".." || name == "/" {
		return "", ErrInvalid
	}
	return name, nil
}

// List returns a folder's contents. Hidden entries (names starting with ".")
// are included only when includeHidden is true.
func (s *Store) List(p string, includeHidden bool) ([]Entry, error) {
	dir := s.Resolve(p)
	items, err := os.ReadDir(dir)
	if err != nil {
		return nil, mapErr(err)
	}
	clean := Clean(p)
	legacy := s.legacySet()
	out := make([]Entry, 0, len(items))
	for _, it := range items {
		hidden := strings.HasPrefix(it.Name(), ".") ||
			legacy[legacyKey(path.Join(clean, it.Name()))]
		if hidden && !includeHidden {
			continue
		}
		info, err := it.Info()
		if err != nil {
			continue // removed while listing
		}
		e := Entry{
			Name:    it.Name(),
			Path:    path.Join(clean, it.Name()),
			IsDir:   it.IsDir(),
			ModTime: info.ModTime().UTC(),
			Hidden:  hidden,
		}
		if !e.IsDir {
			e.Size = info.Size()
		}
		out = append(out, e)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].IsDir != out[j].IsDir {
			return out[i].IsDir
		}
		return sortKey(out[i].Name) < sortKey(out[j].Name)
	})
	return out, nil
}

func (s *Store) Stat(p string) (os.FileInfo, error) {
	info, err := os.Stat(s.Resolve(p))
	return info, mapErr(err)
}

func (s *Store) Mkdir(p string) error {
	if Clean(p) == "/" {
		return ErrExists
	}
	return mapErr(os.MkdirAll(s.Resolve(p), 0o755))
}

func (s *Store) Delete(p string) error {
	if Clean(p) == "/" {
		return ErrInvalid
	}
	full := s.Resolve(p)
	if _, err := os.Lstat(full); err != nil {
		return mapErr(err)
	}
	if err := os.RemoveAll(full); err != nil {
		return err
	}
	return s.updateLegacy(p, "")
}

func (s *Store) Move(from, to string) error {
	if Clean(from) == "/" || Clean(to) == "/" {
		return ErrInvalid
	}
	src, dst := s.Resolve(from), s.Resolve(to)
	if strings.HasPrefix(dst+string(filepath.Separator), src+string(filepath.Separator)) {
		return ErrInvalid // moving a folder into itself
	}
	if _, err := os.Lstat(src); err != nil {
		return mapErr(err)
	}
	if _, err := os.Lstat(dst); err == nil {
		return ErrExists
	}
	if err := os.Rename(src, dst); err != nil {
		return mapErr(err)
	}
	return s.updateLegacy(from, to) // a hidden folder stays hidden
}

// TreeFile is one file in a recursive listing.
type TreeFile struct {
	Path string `json:"path"`
	Size int64  `json:"size"`
}

// Tree lists every file under p, hidden ones included. A missing folder
// gives an empty list, which is what a first phone backup expects.
func (s *Store) Tree(p string) ([]TreeFile, error) {
	root := s.Resolve(p)
	out := []TreeFile{}
	err := filepath.WalkDir(root, func(fp string, d os.DirEntry, err error) error {
		if err != nil {
			if errors.Is(err, os.ErrNotExist) {
				return nil
			}
			return err
		}
		if d.IsDir() || !d.Type().IsRegular() {
			return nil
		}
		info, err := d.Info()
		if err != nil {
			return nil
		}
		rel, _ := filepath.Rel(s.root, fp)
		out = append(out, TreeFile{Path: Clean(filepath.ToSlash(rel)), Size: info.Size()})
		return nil
	})
	return out, err
}

func sortKey(name string) string {
	return strings.ToLower(strings.TrimPrefix(name, "."))
}

// SetHidden hides or shows an entry by adding or removing a leading "." in
// its name, the usual convention on Linux. It returns the new client path.
// This keeps the entry out of normal listings; it is not access control.
func (s *Store) SetHidden(p string, hidden bool) (string, error) {
	clean := Clean(p)
	if clean == "/" {
		return "", ErrInvalid
	}
	dir, name := path.Split(clean)
	if !hidden && s.legacySet()[legacyKey(clean)] {
		if err := s.updateLegacy(clean, ""); err != nil {
			return "", err
		}
	}
	isHidden := strings.HasPrefix(name, ".")
	if isHidden == hidden {
		if _, err := os.Lstat(s.Resolve(clean)); err != nil {
			return "", mapErr(err)
		}
		return clean, nil
	}
	newName := "." + name
	if !hidden {
		newName = strings.TrimLeft(name, ".")
		if newName == "" {
			return "", ErrInvalid
		}
	}
	target := path.Join(dir, newName)
	if err := s.Move(clean, target); err != nil {
		return "", err
	}
	return target, nil
}

// Copy copies a file or folder into the folder toDir. When the name is
// taken there, "name (1)" is used. It returns the new client path.
func (s *Store) Copy(from, toDir string) (string, error) {
	src := s.Resolve(from)
	dstDir := s.Resolve(toDir)
	if Clean(from) == "/" {
		return "", ErrInvalid
	}
	info, err := os.Lstat(src)
	if err != nil {
		return "", mapErr(err)
	}
	if st, err := os.Stat(dstDir); err != nil || !st.IsDir() {
		return "", ErrNotFound
	}
	if info.IsDir() && strings.HasPrefix(dstDir+string(filepath.Separator), src+string(filepath.Separator)) {
		return "", ErrInvalid // copying a folder into itself
	}
	dst := UniquePath(dstDir, filepath.Base(src))
	if info.IsDir() {
		err = copyDir(src, dst)
	} else {
		err = copyFile(src, dst, info.Mode())
	}
	if err != nil {
		os.RemoveAll(dst)
		return "", err
	}
	rel, _ := filepath.Rel(s.root, dst)
	return Clean(filepath.ToSlash(rel)), nil
}

func copyDir(src, dst string) error {
	return filepath.WalkDir(src, func(p string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(src, p)
		target := filepath.Join(dst, rel)
		info, err := d.Info()
		if err != nil {
			return err
		}
		switch {
		case d.IsDir():
			return os.MkdirAll(target, 0o755)
		case info.Mode().IsRegular():
			return copyFile(p, target, info.Mode())
		}
		return nil // skip symlinks and special files
	})
}

func copyFile(src, dst string, mode os.FileMode) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode.Perm()|0o600)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

// UniquePath returns dir/name, or dir/"name (n).ext" when that name is taken.
func UniquePath(dir, name string) string {
	ext := filepath.Ext(name)
	base := strings.TrimSuffix(name, ext)
	candidate := filepath.Join(dir, name)
	for i := 1; ; i++ {
		if _, err := os.Lstat(candidate); errors.Is(err, os.ErrNotExist) {
			return candidate
		}
		candidate = filepath.Join(dir, fmt.Sprintf("%s (%d)%s", base, i, ext))
	}
}

// MoveFile renames src to dst, falling back to copy+delete when they are on
// different filesystems.
func MoveFile(src, dst string) error {
	if err := os.Rename(src, dst); err == nil {
		return nil
	}
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(dst, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		os.Remove(dst)
		return err
	}
	if err := out.Close(); err != nil {
		os.Remove(dst)
		return err
	}
	in.Close()
	return os.Remove(src)
}

func mapErr(err error) error {
	switch {
	case err == nil:
		return nil
	case errors.Is(err, os.ErrNotExist):
		return ErrNotFound
	case errors.Is(err, os.ErrExist):
		return ErrExists
	}
	return err
}
