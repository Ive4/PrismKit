// SPDX-License-Identifier: MIT
package skill

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestInstallPOSIXCLI(t *testing.T) {
	home := t.TempDir()
	opts := Options{HomeDir: home, GOOS: "darwin"}

	if IsCLIInstalledWithOptions(opts) {
		t.Fatalf("expected CLI not installed initially")
	}

	binPath := "/Applications/PrismKit.app/Contents/Helpers/prism's node"
	paths, err := InstallCLIWithOptions(binPath, opts)
	if err != nil {
		t.Fatalf("InstallCLIWithOptions failed: %v", err)
	}
	if len(paths) != 1 {
		t.Fatalf("expected 1 installed CLI path, got %v", paths)
	}
	wantPath := filepath.Join(home, ".local", "bin", "prism-sessions")
	if paths[0] != wantPath {
		t.Fatalf("want path %q, got %q", wantPath, paths[0])
	}
	if !IsCLIInstalledWithOptions(opts) {
		t.Fatalf("expected IsCLIInstalledWithOptions to be true")
	}

	raw, err := os.ReadFile(wantPath)
	if err != nil {
		t.Fatalf("read wrapper: %v", err)
	}
	got := string(raw)
	if !strings.HasPrefix(got, "#!/bin/sh\n") {
		t.Fatalf("missing shebang: %q", got)
	}
	wantExec := `exec '/Applications/PrismKit.app/Contents/Helpers/prism'\''s node' sessions "$@"`
	if !strings.Contains(got, wantExec) {
		t.Fatalf("expected %q in wrapper, got:\n%s", wantExec, got)
	}

	if runtime.GOOS != "windows" {
		info, err := os.Stat(wantPath)
		if err != nil {
			t.Fatalf("stat wrapper: %v", err)
		}
		if info.Mode().Perm()&0o111 == 0 {
			t.Fatalf("expected executable permission on %s, got %o", wantPath, info.Mode().Perm())
		}
	}
}

func TestInstallWindowsCLI_WithAndWithoutLocalBin(t *testing.T) {
	home := t.TempDir()
	localApp := filepath.Join(home, "AppData", "Local")
	opts := Options{HomeDir: home, LocalAppData: localApp, GOOS: "windows"}

	if IsCLIInstalledWithOptions(opts) {
		t.Fatalf("expected CLI not installed initially")
	}

	binPath := `C:\Program Files\PrismNode\prism-node.exe`
	paths, err := InstallCLIWithOptions(binPath, opts)
	if err != nil {
		t.Fatalf("InstallCLIWithOptions (windows) failed: %v", err)
	}
	wantPrimary := filepath.Join(localApp, "PrismNode", "bin", "prism-sessions.cmd")
	if len(paths) != 1 || paths[0] != wantPrimary {
		t.Fatalf("expected only primary path %q, got %v", wantPrimary, paths)
	}
	if !IsCLIInstalledWithOptions(opts) {
		t.Fatalf("expected IsCLIInstalledWithOptions to be true")
	}
	raw, err := os.ReadFile(wantPrimary)
	if err != nil {
		t.Fatalf("read cmd wrapper: %v", err)
	}
	wantCall := `"C:\Program Files\PrismNode\prism-node.exe" sessions %*`
	if !strings.Contains(string(raw), wantCall) {
		t.Fatalf("expected %q in cmd wrapper, got:\n%s", wantCall, string(raw))
	}

	// Now create ~/.local/bin and verify secondary .cmd is also installed.
	localBin := filepath.Join(home, ".local", "bin")
	if err := os.MkdirAll(localBin, 0o755); err != nil {
		t.Fatalf("mkdir .local/bin: %v", err)
	}
	paths2, err := InstallCLIWithOptions(binPath, opts)
	if err != nil {
		t.Fatalf("InstallCLIWithOptions (windows + .local/bin) failed: %v", err)
	}
	wantSecondary := filepath.Join(localBin, "prism-sessions.cmd")
	if len(paths2) != 2 || paths2[0] != wantPrimary || paths2[1] != wantSecondary {
		t.Fatalf("expected [%q %q], got %v", wantPrimary, wantSecondary, paths2)
	}
	if _, err := os.Stat(wantSecondary); err != nil {
		t.Fatalf("secondary .cmd missing: %v", err)
	}
}

func TestInstallSkillAndAll(t *testing.T) {
	home := t.TempDir()
	localApp := filepath.Join(home, "LocalApp")

	if IsSkillInstalled(home) {
		t.Fatalf("expected skill not installed initially")
	}

	cliPaths, skillPaths, err := InstallAll("/usr/local/bin/prism-node", home, localApp)
	if err != nil {
		t.Fatalf("InstallAll failed: %v", err)
	}
	if len(cliPaths) == 0 {
		t.Fatalf("expected at least 1 CLI path")
	}
	if len(skillPaths) != 2 {
		t.Fatalf("expected 2 skill paths, got %v", skillPaths)
	}
	if !IsCLIInstalled(home, localApp) {
		t.Fatalf("expected IsCLIInstalled true after InstallAll")
	}
	if !IsSkillInstalled(home) {
		t.Fatalf("expected IsSkillInstalled true after InstallAll")
	}

	for _, sp := range skillPaths {
		data, err := os.ReadFile(sp)
		if err != nil {
			t.Fatalf("read skill %s: %v", sp, err)
		}
		text := string(data)
		for _, needle := range []string{
			"name: ai-session-digest",
			"prism-sessions digest",
			"prism-sessions outline",
			"prism-sessions excerpt",
			"prism-sessions handoff",
		} {
			if !strings.Contains(text, needle) {
				t.Fatalf("skill file %s missing %q", sp, needle)
			}
		}
	}
}
