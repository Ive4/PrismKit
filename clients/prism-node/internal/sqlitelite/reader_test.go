// SPDX-License-Identifier: MIT
package sqlitelite

import (
	"fmt"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestOpenSingleHandleAndWAL(t *testing.T) {
	sqliteBin, err := exec.LookPath("sqlite3")
	if err != nil {
		t.Skip("sqlite3 binary not available")
	}

	dir := t.TempDir()
	dbPath := filepath.Join(dir, "multi.sqlite")
	sql := `PRAGMA page_size = 4096;
PRAGMA journal_mode = WAL;
CREATE TABLE t1 (id INTEGER PRIMARY KEY, val TEXT);
CREATE TABLE t2 (id INTEGER PRIMARY KEY, name TEXT, score INTEGER);
BEGIN;
INSERT INTO t1 VALUES (1, 'alpha');
INSERT INTO t1 VALUES (2, 'beta');
INSERT INTO t2 VALUES (10, 'one', 100);
INSERT INTO t2 VALUES (20, 'two', 200);
COMMIT;`

	cmd := exec.Command(sqliteBin, dbPath)
	cmd.Stdin = strings.NewReader(sql)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("sqlite3 setup failed: %v\n%s", err, string(out))
	}

	db, err := Open(dbPath)
	if err != nil {
		t.Fatalf("Open failed: %v", err)
	}
	tables, err := db.ListTables()
	if err != nil {
		_ = db.Close()
		t.Fatalf("ListTables failed: %v", err)
	}
	if len(tables) != 2 {
		_ = db.Close()
		t.Fatalf("expected 2 tables, got %d: %+v", len(tables), tables)
	}
	// Mutating returned slice must not corrupt cached metadata on db.
	tables[0].Name = "mutated"
	tablesAgain, err := db.ListTables()
	if err != nil || tablesAgain[0].Name == "mutated" {
		_ = db.Close()
		t.Fatalf("expected ListTables to return a defensive copy, got %+v (err=%v)", tablesAgain, err)
	}

	r1, err := db.ReadTableRows("t1", 0)
	if err != nil || len(r1) != 2 || r1[0].String("val") != "alpha" || r1[1].String("val") != "beta" {
		_ = db.Close()
		t.Fatalf("unexpected t1 rows: %+v err=%v", r1, err)
	}
	r2, err := db.ReadTableRows("t2", 1)
	if err != nil || len(r2) != 1 || r2[0].String("name") != "one" {
		_ = db.Close()
		t.Fatalf("unexpected t2 rows: %+v err=%v", r2, err)
	}

	if err := db.Close(); err != nil {
		t.Fatalf("Close failed: %v", err)
	}
	if _, err := db.ListTables(); err == nil {
		t.Fatalf("expected error after Close")
	}

	// Verify streaming WAL reader handles multiple updates to the same page.
	var upd strings.Builder
	upd.WriteString("BEGIN;\n")
	for i := 1; i <= 5; i++ {
		upd.WriteString(fmt.Sprintf("UPDATE t1 SET val = 'alpha-v%d' WHERE id = 1;\n", i))
	}
	upd.WriteString("COMMIT;\n")
	cmd2 := exec.Command(sqliteBin, dbPath)
	cmd2.Stdin = strings.NewReader(upd.String())
	if out, err := cmd2.CombinedOutput(); err != nil {
		t.Fatalf("sqlite3 update failed: %v\n%s", err, string(out))
	}

	db2, err := Open(dbPath)
	if err != nil {
		t.Fatalf("re-Open failed: %v", err)
	}
	defer db2.Close()
	r1After, err := db2.ReadTableRows("t1", 0)
	if err != nil || len(r1After) != 2 || r1After[0].String("val") != "alpha-v5" {
		t.Fatalf("expected alpha-v5 from WAL overlay, got %+v err=%v", r1After, err)
	}
}
