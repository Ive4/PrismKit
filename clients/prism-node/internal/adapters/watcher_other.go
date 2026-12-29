// SPDX-License-Identifier: MIT
//go:build !darwin && !linux && !windows

package adapters

func newWatcherBackend(_ func(string)) watcherBackend {
	return nil
}
