// SPDX-License-Identifier: MIT
package adapters

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/lingcore/prismkit/clients/prism-node/internal/store"
)

func TestJSONLTailAppendPartialLineAndFallback(t *testing.T) {
	home := t.TempDir()
	dbPath := filepath.Join(t.TempDir(), "hub.sqlite")
	st, err := store.Open(dbPath)
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	defer func() { _ = st.Close() }()

	id := testIdentity()
	scanner := NewScanner(home)
	claudePath := filepath.Join(home, ".claude", "projects", "demo", "tail-1.jsonl")

	line1 := `{"type":"user","cwd":"/repo/demo","timestamp_ms":1000,"message":{"role":"user","content":"turn one prompt"}}` + "\n"
	line2 := `{"type":"assistant","timestamp_ms":1500,"message":{"role":"assistant","content":"turn one reply"}}` + "\n"
	writeFile(t, claudePath, line1+line2)

	// 1. Initial scan parses full file and saves offset + inode cursor.
	res1 := scanner.ScanIncremental(id, nil, nil, st, false)
	if len(res1.Sessions) != 1 || len(res1.UpdatedCursors) != 1 {
		t.Fatalf("initial scan unexpected: sessions=%d cursors=%d", len(res1.Sessions), len(res1.UpdatedCursors))
	}
	if _, err := st.UpsertSessions(res1.Sessions, ""); err != nil {
		t.Fatalf("upsert initial: %v", err)
	}
	if err := st.SaveScanCursors(res1.UpdatedCursors); err != nil {
		t.Fatalf("save cursors: %v", err)
	}
	cur1 := res1.UpdatedCursors[0]
	if cur1.LastOffset != int64(len(line1+line2)) {
		t.Fatalf("expected initial offset=%d, got %d", len(line1+line2), cur1.LastOffset)
	}

	// 2. Append turn 2 + partial (incomplete) trailing JSON line.
	line3 := `{"type":"user","timestamp_ms":2000,"message":{"role":"user","content":"turn two prompt"}}` + "\n"
	line4 := `{"type":"assistant","timestamp_ms":2500,"message":{"role":"assistant","content":"turn two reply"}}` + "\n"
	partial := `{"type":"user","timestamp_ms":3000,"message":{"role":"user","cont`
	f, err := os.OpenFile(claudePath, os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = f.WriteString(line3 + line4 + partial)
	_ = f.Close()
	t1 := time.Now().Add(2 * time.Second)
	_ = os.Chtimes(claudePath, t1, t1)

	cursors, _ := st.AllScanCursors()
	res2 := scanner.ScanIncremental(id, cursors, nil, st, false)
	if len(res2.Sessions) != 0 {
		t.Fatalf("expected tail-append fast path (0 full sessions), got %d", len(res2.Sessions))
	}
	if len(res2.TailAppends) != 1 || len(res2.TailAppends[0].NewTurns) != 1 {
		t.Fatalf("expected 1 tail append with 1 turn, got %+v", res2.TailAppends)
	}
	if res2.TailAppends[0].NewTurns[0].TurnIndex != 2 {
		t.Fatalf("expected TurnIndex=2, got %d", res2.TailAppends[0].NewTurns[0].TurnIndex)
	}
	expectedOff2 := int64(len(line1 + line2 + line3 + line4))
	if res2.UpdatedCursors[0].LastOffset != expectedOff2 {
		t.Fatalf("expected offset stopped before partial line (%d), got %d", expectedOff2, res2.UpdatedCursors[0].LastOffset)
	}
	if err := st.AppendSessionTurns(res2.TailAppends[0].GlobalID, res2.TailAppends[0].NewTurns, res2.TailAppends[0].Meta); err != nil {
		t.Fatalf("AppendSessionTurns: %v", err)
	}
	_ = st.SaveScanCursors(res2.UpdatedCursors)

	// 3. Complete the partial line -> next tail append picks it up as turn 3.
	rest := `ent":"turn three completed"}}` + "\n"
	f, err = os.OpenFile(claudePath, os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = f.WriteString(rest)
	_ = f.Close()
	t2 := time.Now().Add(4 * time.Second)
	_ = os.Chtimes(claudePath, t2, t2)

	cursors, _ = st.AllScanCursors()
	res3 := scanner.ScanIncremental(id, cursors, nil, st, false)
	if len(res3.TailAppends) != 1 || len(res3.TailAppends[0].NewTurns) != 1 || res3.TailAppends[0].NewTurns[0].UserText != "turn three completed" {
		t.Fatalf("expected completed partial line as turn 3 tail append, got %+v", res3.TailAppends)
	}
	_ = st.AppendSessionTurns(res3.TailAppends[0].GlobalID, res3.TailAppends[0].NewTurns, res3.TailAppends[0].Meta)
	_ = st.SaveScanCursors(res3.UpdatedCursors)

	det, ok, err := st.SessionDetail(res1.Sessions[0].GlobalID)
	if err != nil || !ok || len(det.Turns) != 3 {
		t.Fatalf("expected 3 total turns after tail appends, got ok=%v len=%d err=%v", ok, len(det.Turns), err)
	}

	// 4. Append malformed tail JSON -> safe fallback to full parse.
	f, err = os.OpenFile(claudePath, os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = f.WriteString("NOT VALID JSON LINE\n")
	_ = f.Close()
	t3 := time.Now().Add(6 * time.Second)
	_ = os.Chtimes(claudePath, t3, t3)

	cursors, _ = st.AllScanCursors()
	res4 := scanner.ScanIncremental(id, cursors, nil, st, false)
	if len(res4.Sessions) != 1 || len(res4.TailAppends) != 0 {
		t.Fatalf("expected malformed tail to fall back to full parse, got sessions=%d tails=%d", len(res4.Sessions), len(res4.TailAppends))
	}

	// 5. Truncate/shrink file -> safe fallback to full parse.
	_ = st.SaveScanCursors(res4.UpdatedCursors)
	writeFile(t, claudePath, line1+line2)
	t4 := time.Now().Add(8 * time.Second)
	_ = os.Chtimes(claudePath, t4, t4)

	cursors, _ = st.AllScanCursors()
	res5 := scanner.ScanIncremental(id, cursors, nil, st, false)
	if len(res5.Sessions) != 1 || len(res5.TailAppends) != 0 {
		t.Fatalf("expected truncated file to fall back to full parse, got sessions=%d tails=%d", len(res5.Sessions), len(res5.TailAppends))
	}
}

func TestCursorSkipsUnchangedAndDetectsWALChange(t *testing.T) {
	sig := fileStatSig{
		mtimeMs:    1000,
		size:       4096,
		inode:      42,
		walMtimeMs: 1001,
		walSize:    512,
	}
	cur := store.ScanCursor{
		Path:         "/tmp/db.sqlite",
		MtimeMs:      1000,
		SizeBytes:    4096,
		FileInode:    42,
		WalMtimeMs:   1001,
		WalSizeBytes: 512,
	}
	if !cursorMatchesSig(cur, true, sig, parseKindSQLiteOrch) {
		t.Fatalf("expected identical main+WAL cursor to match")
	}

	sigWalChanged := sig
	sigWalChanged.walSize = 1024
	if cursorMatchesSig(cur, true, sigWalChanged, parseKindSQLiteOrch) {
		t.Fatalf("expected WAL size change to invalidate cursor")
	}

	sigInodeChanged := sig
	sigInodeChanged.inode = 99
	if cursorMatchesSig(cur, true, sigInodeChanged, parseKindJSONL) {
		t.Fatalf("expected inode change to invalidate cursor")
	}
}

func TestAntigravityDirectLookupIgnoresScratch(t *testing.T) {
	home := t.TempDir()
	brain := filepath.Join(home, ".gemini", "antigravity", "brain", "conv-abc")
	good := filepath.Join(brain, ".system_generated", "logs", "transcript.jsonl")
	scratch := filepath.Join(brain, "scratch", ".system_generated", "logs", "transcript.jsonl")

	line := fmt.Sprintf(`{"type":"USER_INPUT","timestamp_ms":%d,"content":"hello"}`+"\n", time.Now().UnixMilli())
	writeFile(t, good, line)
	writeFile(t, scratch, line)

	scanner := NewScanner(home)
	jobs := scanner.discoverJobs()
	foundGood, foundScratch := false, false
	for _, j := range jobs {
		if j.path == good {
			foundGood = true
		}
		if strings.Contains(j.path, "scratch") {
			foundScratch = true
		}
	}
	if !foundGood || foundScratch {
		t.Fatalf("expected direct Antigravity lookup good=%v scratch=%v", foundGood, foundScratch)
	}
}

func TestFileWatcherDebounceAndDrain(t *testing.T) {
	root := t.TempDir()
	sub := filepath.Join(root, "proj")
	if err := os.MkdirAll(sub, 0o755); err != nil {
		t.Fatal(err)
	}

	var mu sync.Mutex
	var batches [][]string
	w := NewFileWatcher(80*time.Millisecond, func(paths []string) {
		mu.Lock()
		batches = append(batches, paths)
		mu.Unlock()
	})
	if err := w.Start([]string{root}); err != nil {
		t.Fatalf("Start watcher failed: %v", err)
	}
	defer w.Stop()

	if !w.IsActive() {
		t.Skip("OS watcher backend inactive on this platform")
	}

	// Burst writes inside subdir should coalesce into a single debounced callback.
	target := filepath.Join(sub, "chat.jsonl")
	if err := os.WriteFile(target, []byte(`{"a":1}`+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	time.Sleep(15 * time.Millisecond)
	if err := os.WriteFile(target, []byte(`{"a":1}`+"\n"+`{"a":2}`+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		mu.Lock()
		n := len(batches)
		mu.Unlock()
		if n > 0 {
			break
		}
		time.Sleep(20 * time.Millisecond)
	}

	mu.Lock()
	defer mu.Unlock()
	if len(batches) == 0 {
		t.Fatalf("expected debounced watcher callback to fire for write inside %s", sub)
	}
	// Verify DrainDirtyPaths clears queue cleanly.
	if rem := w.DrainDirtyPaths(); len(rem) != 0 {
		t.Fatalf("expected empty queue after callback flush, got %v", rem)
	}
	// Verify manual recordDirty + immediate DrainDirtyPaths works deterministically.
	w.recordDirty(filepath.Join(root, "manual.jsonl"))
	drained := w.DrainDirtyPaths()
	if len(drained) != 1 || filepath.Base(drained[0]) != "manual.jsonl" {
		t.Fatalf("unexpected drained paths: %v", drained)
	}
}
