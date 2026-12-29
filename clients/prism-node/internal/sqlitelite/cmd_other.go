// SPDX-License-Identifier: MIT
//go:build !windows

package sqlitelite

import "os/exec"

func hideWindow(_ *exec.Cmd) {}
