// SPDX-License-Identifier: MIT
//go:build !windows

package protocol

import "os/exec"

func hideWindow(_ *exec.Cmd) {}
