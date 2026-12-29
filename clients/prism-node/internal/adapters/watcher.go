// SPDX-License-Identifier: MIT
package adapters

import (
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const defaultWatcherDebounce = 1500 * time.Millisecond

// FileWatcher monitors tool session directories for filesystem changes,
// coalesces dirty paths over a debounce window, and invokes an optional callback.
type FileWatcher struct {
	debounce time.Duration
	onDirty  func([]string)

	mu      sync.Mutex
	active  bool
	roots   []string
	dirty   map[string]struct{}
	timer   *time.Timer
	backend watcherBackend
}

type watcherBackend interface {
	start(roots []string) error
	updateRoots(roots []string)
	stop()
}

// NewFileWatcher creates a FileWatcher with the given debounce duration (default 1.5s).
func NewFileWatcher(debounce time.Duration, onDirty func([]string)) *FileWatcher {
	if debounce <= 0 {
		debounce = defaultWatcherDebounce
	}
	return &FileWatcher{
		debounce: debounce,
		onDirty:  onDirty,
		dirty:    make(map[string]struct{}),
	}
}

// Start begins watching existing root directories. If the platform backend is
// unavailable, Start returns nil and IsActive() remains false (graceful fallback).
func (w *FileWatcher) Start(roots []string) error {
	clean := normalizeWatchRoots(roots)

	w.mu.Lock()
	if w.backend != nil {
		w.roots = clean
		b := w.backend
		w.mu.Unlock()
		b.updateRoots(clean)
		return nil
	}
	b := newWatcherBackend(w.recordDirty)
	if b == nil {
		w.roots = clean
		w.active = false
		w.mu.Unlock()
		return nil
	}
	if err := b.start(clean); err != nil {
		w.roots = clean
		w.active = false
		w.mu.Unlock()
		return nil
	}
	w.backend = b
	w.roots = clean
	w.active = true
	w.mu.Unlock()
	return nil
}

// UpdateRoots updates the watched root directories dynamically.
func (w *FileWatcher) UpdateRoots(roots []string) {
	clean := normalizeWatchRoots(roots)
	w.mu.Lock()
	w.roots = clean
	b := w.backend
	active := w.active
	w.mu.Unlock()
	if active && b != nil {
		b.updateRoots(clean)
	}
}

// Stop terminates the watcher and releases all OS handles.
func (w *FileWatcher) Stop() {
	w.mu.Lock()
	b := w.backend
	w.backend = nil
	w.active = false
	if w.timer != nil {
		w.timer.Stop()
		w.timer = nil
	}
	clear(w.dirty)
	w.mu.Unlock()
	if b != nil {
		b.stop()
	}
}

// IsActive reports whether an OS-level watcher backend is actively monitoring roots.
func (w *FileWatcher) IsActive() bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.active
}

// DrainDirtyPaths returns and clears all accumulated dirty paths immediately.
func (w *FileWatcher) DrainDirtyPaths() []string {
	w.mu.Lock()
	defer w.mu.Unlock()
	if w.timer != nil {
		w.timer.Stop()
		w.timer = nil
	}
	if len(w.dirty) == 0 {
		return nil
	}
	out := make([]string, 0, len(w.dirty))
	for p := range w.dirty {
		out = append(out, p)
	}
	clear(w.dirty)
	sort.Strings(out)
	return out
}

func (w *FileWatcher) recordDirty(path string) {
	clean := strings.TrimSpace(path)
	if clean == "" {
		return
	}
	clean = filepath.Clean(clean)

	w.mu.Lock()
	w.dirty[clean] = struct{}{}
	if w.timer != nil {
		w.timer.Stop()
	}
	if w.onDirty != nil {
		delay := w.debounce
		w.timer = time.AfterFunc(delay, w.flushCallback)
	}
	w.mu.Unlock()
}

func (w *FileWatcher) flushCallback() {
	paths := w.DrainDirtyPaths()
	if len(paths) == 0 {
		return
	}
	w.mu.Lock()
	cb := w.onDirty
	w.mu.Unlock()
	if cb != nil {
		cb(paths)
	}
}

func normalizeWatchRoots(roots []string) []string {
	seen := make(map[string]bool, len(roots))
	out := make([]string, 0, len(roots))
	for _, r := range roots {
		r = strings.TrimSpace(r)
		if r == "" {
			continue
		}
		clean := filepath.Clean(r)
		if seen[clean] {
			continue
		}
		info, err := os.Stat(clean)
		if err != nil || !info.IsDir() {
			continue
		}
		seen[clean] = true
		out = append(out, clean)
	}
	sort.Strings(out)
	return out
}

func isSkippedWatchDir(name string) bool {
	switch name {
	case "embedding-models", "node_modules", ".alma-snapshots", ".cache", "Cache", "GPUCache", "Code Cache", "scratch":
		return true
	}
	return false
}

func isWatchableSessionFile(name string) bool {
	lower := strings.ToLower(name)
	for _, suf := range []string{".jsonl", ".json", ".sqlite", ".db", ".sqlite3", ".vscdb", "-wal", ".aider.chat.history.md"} {
		if strings.HasSuffix(lower, suf) {
			return true
		}
	}
	return false
}

type watchTargetSet struct {
	dirs  []string
	files []string
}

func collectWatchTargets(roots []string, maxTotal int) watchTargetSet {
	if maxTotal <= 0 {
		return watchTargetSet{}
	}
	seenDirs := make(map[string]bool)
	dirs := make([]string, 0, 32)
	type fileCandidate struct {
		path    string
		modTime time.Time
	}
	var fileCands []fileCandidate
	seenFiles := make(map[string]bool)

	const maxDepth = 4
	for _, root := range roots {
		rootClean := filepath.Clean(root)
		baseDepth := strings.Count(filepath.ToSlash(rootClean), "/")
		_ = filepath.WalkDir(rootClean, func(path string, d fs.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			curDepth := strings.Count(filepath.ToSlash(filepath.Clean(path)), "/") - baseDepth
			if d.IsDir() {
				if curDepth > 0 && isSkippedWatchDir(d.Name()) {
					return filepath.SkipDir
				}
				if curDepth > maxDepth {
					return filepath.SkipDir
				}
				if !seenDirs[path] && len(dirs) < maxTotal {
					seenDirs[path] = true
					dirs = append(dirs, path)
				}
				return nil
			}
			if isWatchableSessionFile(d.Name()) && !seenFiles[path] {
				if info, ierr := d.Info(); ierr == nil {
					seenFiles[path] = true
					fileCands = append(fileCands, fileCandidate{
						path:    path,
						modTime: info.ModTime(),
					})
				}
			}
			return nil
		})
	}

	remaining := maxTotal - len(dirs)
	var files []string
	if remaining > 0 && len(fileCands) > 0 {
		sort.Slice(fileCands, func(i, j int) bool {
			return fileCands[i].modTime.After(fileCands[j].modTime)
		})
		if len(fileCands) > remaining {
			fileCands = fileCands[:remaining]
		}
		files = make([]string, len(fileCands))
		for i, c := range fileCands {
			files[i] = c.path
		}
	}
	return watchTargetSet{dirs: dirs, files: files}
}
