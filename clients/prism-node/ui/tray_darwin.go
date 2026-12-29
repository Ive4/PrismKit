// SPDX-License-Identifier: MIT
//go:build darwin

package main

import "errors"

// TrayController is a no-op on macOS because gogpu/systray runs its own
// NSApplication loop, which conflicts with Gio's app.Main(). On macOS,
// menu bar residency is provided by the native Swift PrismKit.app client.
type TrayController struct{}

func startSystemTray(_ UIController, _, _ func()) (*TrayController, error) {
	return nil, errors.New("system tray disabled on macOS Gio preview (use PrismKit.app)")
}

func (tc *TrayController) Refresh() {}

func (tc *TrayController) Close() {}
