// SPDX-License-Identifier: MIT

// Package instance enforces a single running prism-node process (CLI daemon or
// desktop UI daemon) per data directory, and lets a second launch ask the
// running instance to bring its window to the front.
package instance

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/protocol"
)

const (
	KindDaemon = "daemon"
	KindUI     = "ui"

	lockFileName = "instance.lock"
	infoFileName = "instance.json"
	tokenHeader  = "X-Prism-Instance-Token"
)

var (
	// ErrAlreadyRunning is returned by Acquire when another process holds the lock.
	ErrAlreadyRunning = errors.New("prism-node is already running")
	// ErrNotActivatable means the running instance has no window to bring forward.
	ErrNotActivatable = errors.New("running prism-node instance cannot be activated")

	errLocked = errors.New("instance lock held")
)

// Info describes the running instance; persisted next to the lock file.
type Info struct {
	PID          int    `json:"pid"`
	Kind         string `json:"kind"`
	ActivateAddr string `json:"activate_addr,omitempty"`
	Token        string `json:"token,omitempty"`
	StartedAtMs  int64  `json:"started_at_ms"`
}

// Guard holds the exclusive instance lock until Release (or process exit).
type Guard struct {
	dataDir string
	file    *os.File

	mu         sync.Mutex
	info       Info
	onActivate func()
	srv        *http.Server
	released   bool
}

func resolveDir(dataDir string) string {
	if d := strings.TrimSpace(dataDir); d != "" {
		return d
	}
	return protocol.DefaultDataDir()
}

// Acquire takes the exclusive per-data-dir lock. It returns ErrAlreadyRunning
// when another prism-node process already owns the directory.
func Acquire(dataDir, kind string) (*Guard, error) {
	dir := resolveDir(dataDir)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(filepath.Join(dir, lockFileName), os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	if err := lockFile(f); err != nil {
		_ = f.Close()
		if errors.Is(err, errLocked) {
			return nil, ErrAlreadyRunning
		}
		return nil, err
	}
	g := &Guard{
		dataDir: dir,
		file:    f,
		info: Info{
			PID:         os.Getpid(),
			Kind:        kind,
			StartedAtMs: time.Now().UnixMilli(),
		},
	}
	if err := g.writeInfoLocked(); err != nil {
		g.Release()
		return nil, err
	}
	return g, nil
}

// SetOnActivate replaces the callback run when a second launch asks for focus.
func (g *Guard) SetOnActivate(fn func()) {
	if g == nil {
		return
	}
	g.mu.Lock()
	g.onActivate = fn
	g.mu.Unlock()
}

// ServeActivation starts a token-protected loopback endpoint that later
// launches call (via Activate) to bring this instance's window forward.
func (g *Guard) ServeActivation(onActivate func()) error {
	if g == nil {
		return nil
	}
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return err
	}
	token := hex.EncodeToString(b)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return err
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/activate", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		if subtle.ConstantTimeCompare([]byte(r.Header.Get(tokenHeader)), []byte(token)) != 1 {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		w.WriteHeader(http.StatusNoContent)
		g.mu.Lock()
		fn := g.onActivate
		g.mu.Unlock()
		if fn != nil {
			go fn()
		}
	})
	srv := &http.Server{Handler: mux, ReadHeaderTimeout: 2 * time.Second}

	g.mu.Lock()
	if g.released {
		g.mu.Unlock()
		_ = ln.Close()
		return errors.New("instance guard released")
	}
	g.onActivate = onActivate
	g.srv = srv
	g.info.ActivateAddr = ln.Addr().String()
	g.info.Token = token
	err = g.writeInfoLocked()
	g.mu.Unlock()

	go func() { _ = srv.Serve(ln) }()
	return err
}

// Release stops the activation endpoint, removes the info file and unlocks.
// Safe to call multiple times and on a nil Guard.
func (g *Guard) Release() {
	if g == nil {
		return
	}
	g.mu.Lock()
	if g.released {
		g.mu.Unlock()
		return
	}
	g.released = true
	srv := g.srv
	g.mu.Unlock()

	if srv != nil {
		_ = srv.Close()
	}
	if cur, err := ReadInfo(g.dataDir); err == nil && cur.PID == os.Getpid() {
		_ = os.Remove(filepath.Join(g.dataDir, infoFileName))
	}
	_ = unlockFile(g.file)
	_ = g.file.Close()
}

// writeInfoLocked atomically persists g.info. Caller holds g.mu (or owns g exclusively).
func (g *Guard) writeInfoLocked() error {
	data, err := json.Marshal(g.info)
	if err != nil {
		return err
	}
	path := filepath.Join(g.dataDir, infoFileName)
	tmp := fmt.Sprintf("%s.%d.tmp", path, os.Getpid())
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}

// ReadInfo loads the running instance description for dataDir.
func ReadInfo(dataDir string) (Info, error) {
	var info Info
	data, err := os.ReadFile(filepath.Join(resolveDir(dataDir), infoFileName))
	if err != nil {
		return info, err
	}
	err = json.Unmarshal(data, &info)
	return info, err
}

// Activate asks the running instance to show/focus its window. It retries
// until timeout to tolerate an instance that is still starting up.
func Activate(dataDir string, timeout time.Duration) (Info, error) {
	deadline := time.Now().Add(timeout)
	client := &http.Client{Timeout: 2 * time.Second}
	var (
		info    Info
		lastErr = errors.New("instance info not available")
	)
	for {
		var err error
		info, err = ReadInfo(dataDir)
		switch {
		case err != nil:
			lastErr = err
		case info.Kind != "" && info.Kind != KindUI:
			return info, ErrNotActivatable
		case info.ActivateAddr == "" || info.Token == "":
			lastErr = errors.New("instance is still starting")
		default:
			if err := postActivate(client, info); err == nil {
				return info, nil
			} else {
				lastErr = err
			}
		}
		if time.Now().After(deadline) {
			return info, lastErr
		}
		time.Sleep(100 * time.Millisecond)
	}
}

func postActivate(client *http.Client, info Info) error {
	req, err := http.NewRequest(http.MethodPost, "http://"+info.ActivateAddr+"/activate", nil)
	if err != nil {
		return err
	}
	req.Header.Set(tokenHeader, info.Token)
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	_ = resp.Body.Close()
	if resp.StatusCode/100 != 2 {
		return fmt.Errorf("activate: unexpected status %d", resp.StatusCode)
	}
	return nil
}
