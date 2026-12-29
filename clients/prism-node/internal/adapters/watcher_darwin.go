// SPDX-License-Identifier: MIT
//go:build darwin

package adapters

import (
	"sync"

	"golang.org/x/sys/unix"
)

type kqueueBackend struct {
	onEvent func(string)

	mu        sync.Mutex
	kq        int
	wakeR     int
	wakeW     int
	roots     []string
	stopFlag  bool
	dirtyRoot bool
	fdToPath  map[int]string
	fdIsDir   map[int]bool
	pathToFD  map[string]int
	done      chan struct{}
}

func newWatcherBackend(onEvent func(string)) watcherBackend {
	return &kqueueBackend{
		onEvent:  onEvent,
		kq:       -1,
		wakeR:    -1,
		wakeW:    -1,
		fdToPath: make(map[int]string),
		fdIsDir:  make(map[int]bool),
		pathToFD: make(map[string]int),
	}
}

func kqueueFDBudget() int {
	var rl unix.Rlimit
	budget := 512
	if err := unix.Getrlimit(unix.RLIMIT_NOFILE, &rl); err == nil && rl.Cur > 0 {
		quarter := int(rl.Cur / 4)
		if quarter < budget {
			budget = quarter
		}
		if budget < 64 {
			budget = 64
		}
	}
	return budget
}

func (k *kqueueBackend) start(roots []string) error {
	kq, err := unix.Kqueue()
	if err != nil {
		return err
	}
	var pipeFDs [2]int
	if err := unix.Pipe(pipeFDs[:]); err != nil {
		_ = unix.Close(kq)
		return err
	}
	unix.CloseOnExec(kq)
	unix.CloseOnExec(pipeFDs[0])
	unix.CloseOnExec(pipeFDs[1])
	_ = unix.SetNonblock(pipeFDs[0], true)
	_ = unix.SetNonblock(pipeFDs[1], true)

	wakeChange := []unix.Kevent_t{{
		Ident:  uint64(pipeFDs[0]),
		Filter: unix.EVFILT_READ,
		Flags:  unix.EV_ADD | unix.EV_ENABLE,
	}}
	if _, err := unix.Kevent(kq, wakeChange, nil, nil); err != nil {
		_ = unix.Close(pipeFDs[0])
		_ = unix.Close(pipeFDs[1])
		_ = unix.Close(kq)
		return err
	}

	k.mu.Lock()
	k.kq = kq
	k.wakeR = pipeFDs[0]
	k.wakeW = pipeFDs[1]
	k.roots = append([]string(nil), roots...)
	k.stopFlag = false
	k.done = make(chan struct{})
	k.mu.Unlock()

	k.syncWatchesLockedFree()
	go k.loop()
	return nil
}

func (k *kqueueBackend) updateRoots(roots []string) {
	k.mu.Lock()
	k.roots = append([]string(nil), roots...)
	k.dirtyRoot = true
	wakeW := k.wakeW
	k.mu.Unlock()
	if wakeW >= 0 {
		_, _ = unix.Write(wakeW, []byte{1})
	}
}

func (k *kqueueBackend) stop() {
	k.mu.Lock()
	k.stopFlag = true
	wakeW := k.wakeW
	done := k.done
	k.mu.Unlock()

	if wakeW >= 0 {
		_, _ = unix.Write(wakeW, []byte{1})
	}
	if done != nil {
		<-done
	}

	k.mu.Lock()
	for fd := range k.fdToPath {
		_ = unix.Close(fd)
	}
	clear(k.fdToPath)
	clear(k.fdIsDir)
	clear(k.pathToFD)
	if k.wakeR >= 0 {
		_ = unix.Close(k.wakeR)
		k.wakeR = -1
	}
	if k.wakeW >= 0 {
		_ = unix.Close(k.wakeW)
		k.wakeW = -1
	}
	if k.kq >= 0 {
		_ = unix.Close(k.kq)
		k.kq = -1
	}
	k.mu.Unlock()
}

func (k *kqueueBackend) syncWatchesLockedFree() {
	k.mu.Lock()
	kq := k.kq
	roots := append([]string(nil), k.roots...)
	k.dirtyRoot = false
	k.mu.Unlock()
	if kq < 0 {
		return
	}

	targets := collectWatchTargets(roots, kqueueFDBudget())
	wanted := make(map[string]bool, len(targets.dirs)+len(targets.files))
	for _, p := range targets.dirs {
		wanted[p] = true
	}
	for _, p := range targets.files {
		wanted[p] = false
	}

	k.mu.Lock()
	defer k.mu.Unlock()
	if k.stopFlag || k.kq < 0 {
		return
	}

	// Remove stale watches.
	for path, fd := range k.pathToFD {
		if _, keep := wanted[path]; !keep {
			_ = unix.Close(fd)
			delete(k.pathToFD, path)
			delete(k.fdToPath, fd)
			delete(k.fdIsDir, fd)
		}
	}

	var changes []unix.Kevent_t
	addWatch := func(path string, isDir bool) {
		if _, exists := k.pathToFD[path]; exists {
			return
		}
		fd, err := unix.Open(path, unix.O_RDONLY|unix.O_EVTONLY|unix.O_CLOEXEC, 0)
		if err != nil {
			return
		}
		k.pathToFD[path] = fd
		k.fdToPath[fd] = path
		k.fdIsDir[fd] = isDir
		changes = append(changes, unix.Kevent_t{
			Ident:  uint64(fd),
			Filter: unix.EVFILT_VNODE,
			Flags:  unix.EV_ADD | unix.EV_ENABLE | unix.EV_CLEAR,
			Fflags: unix.NOTE_WRITE | unix.NOTE_EXTEND | unix.NOTE_RENAME | unix.NOTE_DELETE | unix.NOTE_ATTRIB,
		})
	}

	for _, d := range targets.dirs {
		addWatch(d, true)
	}
	for _, f := range targets.files {
		addWatch(f, false)
	}
	if len(changes) > 0 {
		_, _ = unix.Kevent(k.kq, changes, nil, nil)
	}
}

func (k *kqueueBackend) loop() {
	defer func() {
		k.mu.Lock()
		done := k.done
		k.done = nil
		k.mu.Unlock()
		if done != nil {
			close(done)
		}
	}()

	events := make([]unix.Kevent_t, 64)
	var drainBuf [64]byte
	for {
		k.mu.Lock()
		kq := k.kq
		wakeR := k.wakeR
		stopped := k.stopFlag
		k.mu.Unlock()
		if stopped || kq < 0 {
			return
		}

		n, err := unix.Kevent(kq, nil, events, nil)
		if err != nil {
			if err == unix.EINTR {
				continue
			}
			return
		}

		needResync := false
		for i := 0; i < n; i++ {
			ev := events[i]
			ident := int(ev.Ident)
			if ident == wakeR {
				for {
					rn, rerr := unix.Read(wakeR, drainBuf[:])
					if rn <= 0 || rerr != nil {
						break
					}
				}
				k.mu.Lock()
				stopped = k.stopFlag
				if k.dirtyRoot {
					needResync = true
				}
				k.mu.Unlock()
				if stopped {
					return
				}
				continue
			}

			k.mu.Lock()
			path, ok := k.fdToPath[ident]
			isDir := k.fdIsDir[ident]
			k.mu.Unlock()
			if !ok {
				continue
			}
			if isDir || (ev.Fflags&(unix.NOTE_DELETE|unix.NOTE_RENAME)) != 0 {
				needResync = true
			}
			if k.onEvent != nil {
				k.onEvent(path)
			}
		}

		if needResync {
			k.syncWatchesLockedFree()
		}
	}
}
