// SPDX-License-Identifier: MIT
//go:build !windows && !darwin && !linux && !freebsd && !openbsd && !netbsd && !dragonfly

package instance

import "os"

// Platforms without flock/LockFileEx fall back to no cross-process locking.
func lockFile(*os.File) error   { return nil }
func unlockFile(*os.File) error { return nil }
