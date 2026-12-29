// SPDX-License-Identifier: MIT
//go:build !windows

package service

import "os/exec"

func hideWindow(_ *exec.Cmd) {}
