// SPDX-License-Identifier: MIT
package instance

import (
	"errors"
	"testing"
	"time"
)

func TestAcquireIsExclusivePerDataDir(t *testing.T) {
	dir := t.TempDir()
	g, err := Acquire(dir, KindUI)
	if err != nil {
		t.Fatalf("first acquire: %v", err)
	}
	if _, err := Acquire(dir, KindDaemon); !errors.Is(err, ErrAlreadyRunning) {
		t.Fatalf("second acquire err = %v, want ErrAlreadyRunning", err)
	}
	if other, err := Acquire(t.TempDir(), KindUI); err != nil {
		t.Fatalf("other data dir should be independent: %v", err)
	} else {
		other.Release()
	}
	g.Release()
	g.Release() // idempotent
	g2, err := Acquire(dir, KindUI)
	if err != nil {
		t.Fatalf("acquire after release: %v", err)
	}
	g2.Release()
}

func TestActivateCallsRunningUIInstance(t *testing.T) {
	dir := t.TempDir()
	g, err := Acquire(dir, KindUI)
	if err != nil {
		t.Fatal(err)
	}
	defer g.Release()
	called := make(chan struct{}, 1)
	if err := g.ServeActivation(func() { called <- struct{}{} }); err != nil {
		t.Fatal(err)
	}
	if _, err := Activate(dir, time.Second); err != nil {
		t.Fatalf("activate: %v", err)
	}
	select {
	case <-called:
	case <-time.After(2 * time.Second):
		t.Fatal("activation callback not invoked")
	}
}

func TestActivateDaemonInstanceIsNotActivatable(t *testing.T) {
	dir := t.TempDir()
	g, err := Acquire(dir, KindDaemon)
	if err != nil {
		t.Fatal(err)
	}
	defer g.Release()
	if _, err := Activate(dir, 300*time.Millisecond); !errors.Is(err, ErrNotActivatable) {
		t.Fatalf("err = %v, want ErrNotActivatable", err)
	}
}
