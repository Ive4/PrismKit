// SPDX-License-Identifier: MIT
//go:build !darwin && !linux && !freebsd && !openbsd && !netbsd && !dragonfly

package adapters

import "os"

func fileInode(_ os.FileInfo) uint64 {
	return 0
}
