// SPDX-License-Identifier: MIT
package protocol

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
	"time"
)

func isolateFlClashHooks(t *testing.T, dirs []string, envTailnet, envEndpoint string) {
	t.Helper()
	origDirs := flClashDataDirsFn
	origTailnet := flClashTailnetEnvFn
	origEndpoint := flClashShimEndpointEnvFn
	t.Cleanup(func() {
		flClashDataDirsFn = origDirs
		flClashTailnetEnvFn = origTailnet
		flClashShimEndpointEnvFn = origEndpoint
		resetFlClashInboundCache()
	})
	resetFlClashInboundCache()
	flClashDataDirsFn = func() []string { return dirs }
	flClashTailnetEnvFn = func() string { return envTailnet }
	flClashShimEndpointEnvFn = func() string { return envEndpoint }
}

func TestParseFlClashAcceptedJSON(t *testing.T) {
	t.Run("missing port in empty inbound", func(t *testing.T) {
		data := []byte(`{"inbound":{"tcp":[],"udp":[]}}`)
		got, err := parseFlClashAcceptedJSON(data, 37225, "", "")
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !got.Detected || got.TailnetID != "default" || got.Port != 37225 || got.TCPAllowed || len(got.AllowedTCP) != 0 {
			t.Fatalf("unexpected status: %+v", got)
		}
	})

	t.Run("port allowed in inbounds.default.tcp", func(t *testing.T) {
		data := []byte(`{
			"inbound":{"tcp":[8080],"udp":[]},
			"inbounds":{"default":{"tcp":[37225, 8080, 37225, 0, 70000],"udp":[37226]}}
		}`)
		got, err := parseFlClashAcceptedJSON(data, 37225, "", "")
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !got.Detected || got.TailnetID != "default" || !got.TCPAllowed {
			t.Fatalf("expected TCPAllowed=true on default, got %+v", got)
		}
		wantPorts := []int{8080, 37225}
		if !reflect.DeepEqual(got.AllowedTCP, wantPorts) {
			t.Fatalf("AllowedTCP = %v, want %v", got.AllowedTCP, wantPorts)
		}
	})

	t.Run("multi-tailnet control-url match does not inherit default ports", func(t *testing.T) {
		data := []byte(`{
			"inbound":{"tcp":[37225],"udp":[]},
			"inbounds":{
				"default":{"tcp":[37225],"udp":[]},
				"hswl":{"tcp":[],"udp":[]}
			},
			"recipe":{"patch":[
				{"op":"replace","path":"/mesh","value":{"tailnets":[
					{"id":"default","enable":true},
					{"id":"hswl","enable":true,"control-url":"https://nb.xzgboss.com"}
				]}}
			]}
		}`)
		got, err := parseFlClashAcceptedJSON(data, 37225, "nb.xzgboss.com", "")
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if got.TailnetID != "hswl" {
			t.Fatalf("TailnetID = %q, want %q", got.TailnetID, "hswl")
		}
		if got.TCPAllowed {
			t.Fatalf("expected hswl NOT to inherit default TCPAllowed, got %+v", got)
		}
	})

	t.Run("multi-tailnet missing key does not inherit top-level default", func(t *testing.T) {
		data := []byte(`{
			"inbound":{"tcp":[37225],"udp":[]},
			"inbounds":{
				"default":{"tcp":[37225],"udp":[]}
			},
			"recipe":{"patch":[
				{"op":"replace","path":"/mesh","value":{"tailnets":[
					{"id":"default","enable":true},
					{"id":"hswl","enable":true,"control-url":"https://nb.xzgboss.com"}
				]}}
			]}
		}`)
		got, err := parseFlClashAcceptedJSON(data, 37225, "nb.xzgboss.com", "")
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if got.TailnetID != "hswl" || got.TCPAllowed {
			t.Fatalf("expected hswl TCPAllowed=false, got %+v", got)
		}
	})

	t.Run("FLCLASH_TAILNET env override takes precedence", func(t *testing.T) {
		data := []byte(`{
			"inbound":{"tcp":[],"udp":[]},
			"inbounds":{
				"default":{"tcp":[37225],"udp":[]},
				"custom":{"tcp":[12345],"udp":[]}
			}
		}`)
		got, err := parseFlClashAcceptedJSON(data, 12345, "default", "custom")
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if got.TailnetID != "custom" || !got.TCPAllowed {
			t.Fatalf("expected env override to select custom with TCPAllowed=true, got %+v", got)
		}
	})

	t.Run("fallback to top-level inbound when inbounds map is empty", func(t *testing.T) {
		data := []byte(`{"inbound":{"tcp":[37225],"udp":[]},"inbounds":{}}`)
		got, err := parseFlClashAcceptedJSON(data, 37225, "", "")
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !got.TCPAllowed || got.TailnetID != "default" {
			t.Fatalf("expected fallback TCPAllowed=true, got %+v", got)
		}
	})

	t.Run("malformed JSON returns error", func(t *testing.T) {
		if _, err := parseFlClashAcceptedJSON([]byte(`{not-json`), 37225, "", ""); err == nil {
			t.Fatalf("expected error on malformed JSON")
		}
	})
}

func TestCheckFlClashInboundPortAndFingerprint(t *testing.T) {
	t.Run("not detected when no files exist", func(t *testing.T) {
		dir := t.TempDir()
		isolateFlClashHooks(t, []string{dir}, "", "")
		got := CheckFlClashInboundPort(37225, "", true)
		if got.Detected {
			t.Fatalf("expected Detected=false, got %+v", got)
		}
		if _, _, _, ok := FlClashAcceptedFingerprint(); ok {
			t.Fatalf("expected fingerprint ok=false")
		}
	})

	t.Run("detects missing then allowed port and fingerprint change", func(t *testing.T) {
		dir := t.TempDir()
		accepted := filepath.Join(dir, "accepted.json")
		if err := os.WriteFile(accepted, []byte(`{"inbound":{"tcp":[],"udp":[]}}`), 0o600); err != nil {
			t.Fatalf("write accepted.json: %v", err)
		}
		isolateFlClashHooks(t, []string{dir}, "", "")

		got1 := CheckFlClashInboundPort(37225, "", true)
		if !got1.Detected || got1.TCPAllowed || got1.ConfigPath != accepted {
			t.Fatalf("unexpected initial status: %+v", got1)
		}
		p1, m1, s1, ok1 := FlClashAcceptedFingerprint()
		if !ok1 || p1 != accepted {
			t.Fatalf("unexpected initial fingerprint: path=%q ok=%v", p1, ok1)
		}

		// Ensure modtime or size changes reliably across filesystems.
		time.Sleep(15 * time.Millisecond)
		if err := os.WriteFile(accepted, []byte(`{"inbound":{"tcp":[37225],"udp":[]}}`), 0o600); err != nil {
			t.Fatalf("rewrite accepted.json: %v", err)
		}
		p2, m2, s2, ok2 := FlClashAcceptedFingerprint()
		if !ok2 || p2 != accepted || (m1 == m2 && s1 == s2) {
			t.Fatalf("expected fingerprint change: before=(%d,%d) after=(%d,%d) ok=%v", m1, s1, m2, s2, ok2)
		}

		got2 := CheckFlClashInboundPort(37225, "", true)
		if !got2.Detected || !got2.TCPAllowed {
			t.Fatalf("expected TCPAllowed=true after rewrite, got %+v", got2)
		}
	})

	t.Run("detects shim endpoint without accepted.json", func(t *testing.T) {
		dir := t.TempDir()
		shimDir := filepath.Join(dir, "tailscale-shim")
		if err := os.MkdirAll(shimDir, 0o700); err != nil {
			t.Fatalf("mkdir shimDir: %v", err)
		}
		if err := os.WriteFile(filepath.Join(shimDir, "endpoint"), []byte("http://127.0.0.1:12345/v1/cli\ntok\n"), 0o600); err != nil {
			t.Fatalf("write endpoint: %v", err)
		}
		isolateFlClashHooks(t, []string{dir}, "", "")

		got := CheckFlClashInboundPort(37225, "", true)
		if !got.Detected || got.TCPAllowed || got.TailnetID != "default" {
			t.Fatalf("unexpected shim-only status: %+v", got)
		}
	})

	t.Run("corrupt accepted.json surfaces ParseErr", func(t *testing.T) {
		dir := t.TempDir()
		accepted := filepath.Join(dir, "accepted.json")
		if err := os.WriteFile(accepted, []byte(`{corrupt`), 0o600); err != nil {
			t.Fatalf("write corrupt accepted.json: %v", err)
		}
		isolateFlClashHooks(t, []string{dir}, "", "")

		got := CheckFlClashInboundPort(37225, "", true)
		if !got.Detected || got.TCPAllowed || got.ParseErr == "" {
			t.Fatalf("expected ParseErr on corrupt accepted.json, got %+v", got)
		}
	})
}
