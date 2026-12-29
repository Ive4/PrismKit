// SPDX-License-Identifier: MIT
//go:build linux

package adapters

import (
	"path/filepath"
	"sync"
	"unsafe"

	"golang.org/x/sys/unix"
)

type inotifyBackend struct {
	onEvent func(string)

	mu        sync.Mutex
	fd        int
	wakeR     int
	wakeW     int
	roots     []string
	stopFlag  bool
	dirtyRoot bool
	wdToPath  map[int32]string
	pathToWD  map[string]int32
	done      chan struct{}
}

func newWatcherBackend(onEvent func(string)) watcherBackend {
	return &inotifyBackend{
		onEvent:  onEvent,
		fd:       -1,
		wakeR:    -1,
		wakeW:    -1,
		wdToPath: make(map[int32]string),
		pathToWD: make(map[string]int32),
	}
}

func (b *inotifyBackend) start(roots []string) error {
	fd, err := unix.InotifyInit1(unix.IN_CLOEXEC | unix.IN_NONBLOCK)
	if err != nil {
		return err
	}
	var pipeFDs [2]int
	if err := unix.Pipe2(pipeFDs[:], unix.O_CLOEXEC|unix.O_NONBLOCK); err != nil {
		_ = unix.Close(fd)
		return err
	}

	b.mu.Lock()
	b.fd = fd
	b.wakeR = pipeFDs[0]
	b.wakeW = pipeFDs[1]
	b.roots = append([]string(nil), roots...)
	b.stopFlag = false
	b.done = make(chan struct{})
	b.mu.Unlock()

	b.syncWatches()
	go b.loop()
	return nil
}

func (b *inotifyBackend) updateRoots(roots []string) {
	b.mu.Lock()
	b.roots = append([]string(nil), roots...)
	b.dirtyRoot = true
	wakeW := b.wakeW
	b.mu.Unlock()
	if wakeW >= 0 {
		_, _ = unix.Write(wakeW, []byte{1})
	}
}

func (b *inotifyBackend) stop() {
	b.mu.Lock()
	b.stopFlag = true
	wakeW := b.wakeW
	done := b.done
	b.mu.Unlock()

	if wakeW >= 0 {
		_, _ = unix.Write(wakeW, []byte{1})
	}
	if done != nil {
		<-done
	}

	b.mu.Lock()
	for wd := range b.wdToPath {
		_, _ = unix.InotifyRmWatch(b.fd, uint32(wd))
	}
	clear(b.wdToPath)
	clear(b.pathToWD)
	if b.wakeR >= 0 {
		_ = unix.Close(b.wakeR)
		b.wakeR = -1
	}
	if b.wakeW >= 0 {
		_ = unix.Close(b.wakeW)
		b.wakeW = -1
	}
	if b.fd >= 0 {
		_ = unix.Close(b.fd)
		b.fd = -1
	}
	b.mu.Unlock()
}

func (b *inotifyBackend) syncWatches() {
	b.mu.Lock()
	roots := append([]string(nil), b.roots...)
	b.dirtyRoot = false
	fd := b.fd
	b.mu.Unlock()
	if fd < 0 {
		return
	}

	targets := collectWatchTargets(roots, 1024)
	wanted := make(map[string]bool, len(targets.dirs))
	for _, d := range targets.dirs {
		wanted[d] = true
	}

	b.mu.Lock()
	defer b.mu.Unlock()
	if b.stopFlag || b.fd < 0 {
		return
	}

	for path, wd := range b.pathToWD {
		if !wanted[path] {
			_, _ = unix.InotifyRmWatch(b.fd, uint32(wd))
			delete(b.pathToWD, path)
			delete(b.wdToPath, wd)
		}
	}

	const mask = unix.IN_MODIFY | unix.IN_CLOSE_WRITE | unix.IN_CREATE | unix.IN_DELETE | unix.IN_MOVED_FROM | unix.IN_MOVED_TO
	for _, d := range targets.dirs {
		if _, exists := b.pathToWD[d]; exists {
			continue
		}
		wd, err := unix.InotifyAddWatch(b.fd, d, mask)
		if err != nil {
			continue
		}
		b.pathToWD[d] = int32(wd)
		b.wdToPath[int32(wd)] = d
	}
}

func (b *inotifyBackend) loop() {
	defer func() {
		b.mu.Lock()
		done := b.done
		b.done = nil
		b.mu.Unlock()
		if done != nil {
			close(done)
		}
	}()

	buf := make([]byte, 32*1024)
	var drainBuf [64]byte
	for {
		b.mu.Lock()
		fd := b.fd
		wakeR := b.wakeR
		stopped := b.stopFlag
		b.mu.Unlock()
		if stopped || fd < 0 {
			return
		}

		pollFDs := []unix.PollFd{
			{Fd: int32(fd), Events: unix.POLLIN},
			{Fd: int32(wakeR), Events: unix.POLLIN},
		}
		n, err := unix.Poll(pollFDs, -1)
		if err != nil {
			if err == unix.EINTR {
				continue
			}
			return
		}
		if n <= 0 {
			continue
		}

		needResync := false
		if pollFDs[1].Revents&unix.POLLIN != 0 {
			for {
				rn, rerr := unix.Read(wakeR, drainBuf[:])
				if rn <= 0 || rerr != nil {
					break
				}
			}
			b.mu.Lock()
			stopped = b.stopFlag
			if b.dirtyRoot {
				needResync = true
			}
			b.mu.Unlock()
			if stopped {
				return
			}
		}

		if pollFDs[0].Revents&unix.POLLIN != 0 {
			for {
				rn, rerr := unix.Read(fd, buf)
				if rn <= 0 || rerr != nil {
					break
				}
				offset := 0
				for offset+unix.SizeofInotifyEvent <= rn {
					ev := (*unix.InotifyEvent)(unsafe.Pointer(&buf[offset]))
					nameLen := int(ev.Len)
					offset += unix.SizeofInotifyEvent
					var name string
					if nameLen > 0 && offset+nameLen <= rn {
						raw := buf[offset : offset+nameLen]
						end := 0
						for end < len(raw) && raw[end] != 0 {
							end++
						}
						name = string(raw[:end])
					}
					offset += nameLen

					b.mu.Lock()
					dir, ok := b.wdToPath[ev.Wd]
					b.mu.Unlock()
					if !ok {
						continue
					}
					fullPath := dir
					if name != "" {
						fullPath = filepath.Join(dir, name)
					}
					if ev.Mask&(unix.IN_CREATE|unix.IN_MOVED_TO|unix.IN_DELETE|unix.IN_MOVED_FROM) != 0 && ev.Mask&unix.IN_ISDIR != 0 {
						needResync = true
					}
					if b.onEvent != nil {
						b.onEvent(fullPath)
					}
				}
			}
		}

		if needResync {
			b.syncWatches()
		}
	}
}
