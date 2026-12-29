// SPDX-License-Identifier: MIT
package service

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

const (
	macLabel      = "io.prismkit.prism-node"
	linuxUnitName = "prism-node.service"
	winTaskName   = "PrismKitNode"
)

// Install configures user-level auto-start for prism-node serve.
func Install(binPath, dataDir string, port int, allowLAN bool) (string, error) {
	args := []string{"serve", "--port", fmt.Sprintf("%d", port)}
	if dataDir != "" {
		args = append(args, "--data-dir", dataDir)
	}
	if allowLAN {
		args = append(args, "--allow-lan")
	}
	return InstallWithArgs(binPath, args)
}

// InstallWithArgs configures user-level auto-start using arbitrary CLI arguments
// (used by both the headless CLI and the GUI client with --minimized).
func InstallWithArgs(binPath string, args []string) (string, error) {
	if binPath == "" {
		exe, err := os.Executable()
		if err != nil {
			return "", err
		}
		binPath, _ = filepath.Abs(exe)
	}

	switch runtime.GOOS {
	case "darwin":
		return installLaunchd(binPath, args)
	case "linux":
		return installSystemd(binPath, args)
	case "windows":
		return installWindowsTask(binPath, args)
	default:
		return "", fmt.Errorf("unsupported OS: %s", runtime.GOOS)
	}
}

// IsInstalled reports whether the user-level auto-start entry currently exists.
func IsInstalled() bool {
	switch runtime.GOOS {
	case "darwin":
		_, err := os.Stat(launchdPlistPath())
		return err == nil
	case "linux":
		_, err := os.Stat(systemdUnitPath())
		return err == nil
	case "windows":
		cmd := exec.Command("schtasks", "/Query", "/TN", winTaskName)
		hideWindow(cmd)
		err := cmd.Run()
		return err == nil
	default:
		return false
	}
}

// Uninstall removes the user-level auto-start entry.
func Uninstall() (string, error) {
	switch runtime.GOOS {
	case "darwin":
		return uninstallLaunchd()
	case "linux":
		return uninstallSystemd()
	case "windows":
		return uninstallWindowsTask()
	default:
		return "", fmt.Errorf("unsupported OS: %s", runtime.GOOS)
	}
}

// Status reports whether the user-level auto-start service is installed.
func Status() (string, error) {
	switch runtime.GOOS {
	case "darwin":
		p := launchdPlistPath()
		if _, err := os.Stat(p); err != nil {
			return "not installed (" + p + ")", nil
		}
		out, _ := exec.Command("launchctl", "list", macLabel).CombinedOutput()
		if len(out) > 0 && !strings.Contains(string(out), "Could not find") {
			return "installed and loaded: " + p, nil
		}
		return "installed (not currently loaded): " + p, nil
	case "linux":
		p := systemdUnitPath()
		if _, err := os.Stat(p); err != nil {
			return "not installed (" + p + ")", nil
		}
		out, _ := exec.Command("systemctl", "--user", "is-active", linuxUnitName).CombinedOutput()
		return fmt.Sprintf("installed (%s): %s", strings.TrimSpace(string(out)), p), nil
	case "windows":
		cmd := exec.Command("schtasks", "/Query", "/TN", winTaskName)
		hideWindow(cmd)
		out, err := cmd.CombinedOutput()
		if err != nil {
			return "not installed (" + winTaskName + ")", nil
		}
		return "installed:\n" + strings.TrimSpace(string(out)), nil
	default:
		return "", fmt.Errorf("unsupported OS: %s", runtime.GOOS)
	}
}

func launchdPlistPath() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Library", "LaunchAgents", macLabel+".plist")
}

func installLaunchd(binPath string, args []string) (string, error) {
	home, _ := os.UserHomeDir()
	logDir := filepath.Join(home, "Library", "Logs")
	_ = os.MkdirAll(logDir, 0o755)
	plistPath := launchdPlistPath()
	if err := os.MkdirAll(filepath.Dir(plistPath), 0o755); err != nil {
		return "", err
	}

	var b strings.Builder
	b.WriteString(`<?xml version="1.0" encoding="UTF-8"?>` + "\n")
	b.WriteString(`<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">` + "\n")
	b.WriteString(`<plist version="1.0"><dict>` + "\n")
	b.WriteString("  <key>Label</key><string>" + macLabel + "</string>\n")
	b.WriteString("  <key>ProgramArguments</key><array>\n")
	b.WriteString("    <string>" + xmlEscape(binPath) + "</string>\n")
	for _, a := range args {
		b.WriteString("    <string>" + xmlEscape(a) + "</string>\n")
	}
	b.WriteString("  </array>\n")
	b.WriteString("  <key>RunAtLoad</key><true/>\n")
	b.WriteString("  <key>KeepAlive</key><true/>\n")
	b.WriteString("  <key>StandardOutPath</key><string>" + xmlEscape(filepath.Join(logDir, "prism-node.log")) + "</string>\n")
	b.WriteString("  <key>StandardErrorPath</key><string>" + xmlEscape(filepath.Join(logDir, "prism-node.err.log")) + "</string>\n")
	b.WriteString("</dict></plist>\n")

	if err := os.WriteFile(plistPath, []byte(b.String()), 0o644); err != nil {
		return "", err
	}
	_ = exec.Command("launchctl", "unload", plistPath).Run()
	if out, err := exec.Command("launchctl", "load", "-w", plistPath).CombinedOutput(); err != nil {
		return plistPath, fmt.Errorf("wrote %s but launchctl load failed: %v (%s)", plistPath, err, strings.TrimSpace(string(out)))
	}
	return "installed and started LaunchAgent: " + plistPath, nil
}

func uninstallLaunchd() (string, error) {
	plistPath := launchdPlistPath()
	_ = exec.Command("launchctl", "unload", "-w", plistPath).Run()
	if err := os.Remove(plistPath); err != nil && !os.IsNotExist(err) {
		return "", err
	}
	return "removed LaunchAgent: " + plistPath, nil
}

func systemdUnitPath() string {
	home, _ := os.UserHomeDir()
	xdg := os.Getenv("XDG_CONFIG_HOME")
	if xdg == "" {
		xdg = filepath.Join(home, ".config")
	}
	return filepath.Join(xdg, "systemd", "user", linuxUnitName)
}

func installSystemd(binPath string, args []string) (string, error) {
	unitPath := systemdUnitPath()
	if err := os.MkdirAll(filepath.Dir(unitPath), 0o755); err != nil {
		return "", err
	}
	quoted := make([]string, 0, len(args)+1)
	quoted = append(quoted, quoteArg(binPath))
	for _, a := range args {
		quoted = append(quoted, quoteArg(a))
	}
	unit := fmt.Sprintf(`[Unit]
Description=PrismKit AI Session Node Worker
After=network-online.target

[Service]
Type=simple
ExecStart=%s
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
`, strings.Join(quoted, " "))

	if err := os.WriteFile(unitPath, []byte(unit), 0o644); err != nil {
		return "", err
	}
	_ = exec.Command("systemctl", "--user", "daemon-reload").Run()
	if out, err := exec.Command("systemctl", "--user", "enable", "--now", linuxUnitName).CombinedOutput(); err != nil {
		return unitPath, fmt.Errorf("wrote %s but systemctl enable failed: %v (%s)", unitPath, err, strings.TrimSpace(string(out)))
	}
	return "installed and started systemd user service: " + unitPath, nil
}

func uninstallSystemd() (string, error) {
	unitPath := systemdUnitPath()
	_ = exec.Command("systemctl", "--user", "disable", "--now", linuxUnitName).Run()
	if err := os.Remove(unitPath); err != nil && !os.IsNotExist(err) {
		return "", err
	}
	_ = exec.Command("systemctl", "--user", "daemon-reload").Run()
	return "removed systemd user service: " + unitPath, nil
}

func installWindowsTask(binPath string, args []string) (string, error) {
	cmdParts := make([]string, 0, len(args)+1)
	cmdParts = append(cmdParts, `"`+strings.ReplaceAll(binPath, `"`, `\"`)+`"`)
	for _, a := range args {
		if strings.ContainsAny(a, " \t") {
			cmdParts = append(cmdParts, `"`+strings.ReplaceAll(a, `"`, `\"`)+`"`)
		} else {
			cmdParts = append(cmdParts, a)
		}
	}
	tr := strings.Join(cmdParts, " ")
	cmd := exec.Command("schtasks", "/Create", "/SC", "ONLOGON", "/TN", winTaskName, "/TR", tr, "/F")
	hideWindow(cmd)
	out, err := cmd.CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("schtasks failed: %v (%s)", err, strings.TrimSpace(string(out)))
	}
	return "installed Windows Scheduled Task: " + winTaskName, nil
}

func uninstallWindowsTask() (string, error) {
	cmd := exec.Command("schtasks", "/Delete", "/TN", winTaskName, "/F")
	hideWindow(cmd)
	out, err := cmd.CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("schtasks delete failed: %v (%s)", err, strings.TrimSpace(string(out)))
	}
	return "removed Windows Scheduled Task: " + winTaskName, nil
}

func xmlEscape(s string) string {
	r := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;", `"`, "&quot;")
	return r.Replace(s)
}

func quoteArg(s string) string {
	if strings.ContainsAny(s, " \t\"") {
		return `"` + strings.ReplaceAll(s, `"`, `\"`) + `"`
	}
	return s
}
