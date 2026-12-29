// SPDX-License-Identifier: MIT
//go:build windows

package adapters

import (
	"path/filepath"
	"sync"
	"unsafe"

	"golang.org/x/sys/windows"
)

type windowsBackend struct {
	onEvent func(string)

	mu        sync.Mutex
	stopEvent windows.Handle
	roots     []string
	cancels   []windows.Handle
	wg        sync.WaitGroup
}

func newWatcherBackend(onEvent func(string)) watcherBackend {
	return &windowsBackend{onEvent: onEvent}
}

func (b *windowsBackend) start(roots []string) error {
	ev, err := windows.CreateEvent(nil, 1, 0, nil)
	if err != nil {
		return err
	}
	b.mu.Lock()
	b.stopEvent = ev
	b.roots = append([]string(nil), roots...)
	b.mu.Unlock()

	b.launchWatchers(roots)
	return nil
}

func (b *windowsBackend) updateRoots(roots []string) {
	b.stopWatchersOnly()
	b.mu.Lock()
	b.roots = append([]string(nil), roots...)
	if b.stopEvent != 0 {
		_ = windows.ResetEvent(b.stopEvent)
	}
	b.mu.Unlock()
	b.launchWatchers(roots)
}

func (b *windowsBackend) stopWatchersOnly() {
	b.mu.Lock()
	ev := b.stopEvent
	if ev != 0 {
		_ = windows.SetEvent(ev)
	}
	cancels := append([]windows.Handle(nil), b.cancels...)
	b.cancels = nil
	b.mu.Unlock()
	for _, h := range cancels {
		_ = windows.CancelIoEx(h, nil)
	}
	b.wg.Wait()
}

func (b *windowsBackend) stop() {
	b.stopWatchersOnly()
	b.mu.Lock()
	if b.stopEvent != 0 {
		_ = windows.CloseHandle(b.stopEvent)
		b.stopEvent = 0
	}
	b.mu.Unlock()
}

func (b *windowsBackend) launchWatchers(roots []string) {
	for _, root := range roots {
		rootCopy := root
		p, err := windows.UTF16PtrFromString(rootCopy)
		if err != nil {
			continue
		}
		h, err := windows.CreateFile(
			p,
			windows.FILE_LIST_DIRECTORY,
			windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE,
			nil,
			windows.OPEN_EXISTING,
			windows.FILE_FLAG_BACKUP_SEMANTICS|windows.FILE_FLAG_OVERLAPPED,
			0,
		)
		if err != nil {
			continue
		}
		b.mu.Lock()
		b.cancels = append(b.cancels, h)
		stopEv := b.stopEvent
		b.wg.Add(1)
		b.mu.Unlock()

		go b.watchRoot(h, stopEv, rootCopy)
	}
}

func (b *windowsBackend) watchRoot(dirHandle, stopEv windows.Handle, root string) {
	defer b.wg.Done()
	defer windows.CloseHandle(dirHandle)

	ioEv, err := windows.CreateEvent(nil, 1, 0, nil)
	if err != nil {
		return
	}
	defer windows.CloseHandle(ioEv)

	const notifyMask = windows.FILE_NOTIFY_CHANGE_FILE_NAME |
		windows.FILE_NOTIFY_CHANGE_DIR_NAME |
		windows.FILE_NOTIFY_CHANGE_LAST_WRITE |
		windows.FILE_NOTIFY_CHANGE_SIZE

	buf := make([]byte, 32*1024)
	handles := []windows.Handle{stopEv, ioEv}

	for {
		var ov windows.Overlapped
		ov.HEvent = ioEv
		_ = windows.ResetEvent(ioEv)

		var bytesReturned uint32
		err := windows.ReadDirectoryChanges(
			dirHandle,
			&buf[0],
			uint32(len(buf)),
			true,
			notifyMask,
			&bytesReturned,
			&ov,
			0,
		)
		if err != nil && err != windows.ERROR_IO_PENDING {
			return
		}

		waitRes, werr := windows.WaitForMultipleObjects(handles, false, windows.INFINITE)
		if werr != nil || waitRes == windows.WAIT_OBJECT_0 {
			return
		}
		if waitRes != windows.WAIT_OBJECT_0+1 {
			return
		}

		if err := windows.GetOverlappedResult(dirHandle, &ov, &bytesReturned, false); err != nil {
			if err == windows.ERROR_OPERATION_ABORTED {
				return
			}
			continue
		}
		if bytesReturned == 0 {
			continue
		}

		offset := uint32(0)
		for offset < bytesReturned {
			info := (*windows.FileNotifyInformation)(unsafe.Pointer(&buf[offset]))
			nameLen := info.FileNameLength / 2
			if nameLen > 0 {
				nameSlice := unsafe.Slice(&info.FileName, nameLen)
				rel := windows.UTF16ToString(nameSlice)
				if b.onEvent != nil && rel != "" {
					b.onEvent(filepath.Join(root, rel))
				}
			}
			if info.NextEntryOffset == 0 {
				break
			}
			offset += info.NextEntryOffset
		}
	}
}
