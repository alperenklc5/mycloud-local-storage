// Package storage maps client-facing paths ("/photos/2024") onto a single
// root directory on disk and performs the basic file operations.
// Every client path is cleaned so it can never escape the root.
package storage

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

var (
	ErrNotFound = errors.New("not found")
	ErrExists   = errors.New("already exists")
	ErrInvalid  = errors.New("invalid path")
)

type Store struct {
	root string
}

type Entry struct {
	Name    string    `json:"name"`
	Path    string    `json:"path"`
	IsDir   bool      `json:"isDir"`
	Size    int64     `json:"size"`
	ModTime time.Time `json:"modTime"`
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

func (s *Store) List(p string) ([]Entry, error) {
	dir := s.Resolve(p)
	items, err := os.ReadDir(dir)
	if err != nil {
		return nil, mapErr(err)
	}
	clean := Clean(p)
	out := make([]Entry, 0, len(items))
	for _, it := range items {
		if strings.HasPrefix(it.Name(), ".") {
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
		return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name)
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
	return os.RemoveAll(full)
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
	return mapErr(os.Rename(src, dst))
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
