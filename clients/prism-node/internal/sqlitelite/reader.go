// SPDX-License-Identifier: MIT
package sqlitelite

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"strings"
	"time"
	"unicode/utf16"
)

const sqliteMagic = "SQLite format 3\x00"

const (
	walMagicLE = 0x377f0682
	walMagicBE = 0x377f0683
)

const maxTreeDepth = 64

// TableInfo describes a table discovered in sqlite_schema.
type TableInfo struct {
	Name     string
	RootPage uint32
	SQL      string
	Columns  []string
	PKColIdx int // index of INTEGER PRIMARY KEY column, or -1
}

// Row represents a single row keyed by column name.
type Row map[string]any

// String returns a column value formatted as string if present.
func (r Row) String(col string) string {
	v, ok := r[col]
	if !ok || v == nil {
		return ""
	}
	switch t := v.(type) {
	case string:
		return t
	case []byte:
		return string(t)
	case int64:
		return fmt.Sprintf("%d", t)
	case float64:
		if t == math.Trunc(t) {
			return fmt.Sprintf("%.0f", t)
		}
		return fmt.Sprintf("%g", t)
	default:
		return fmt.Sprintf("%v", t)
	}
}

// Int64 returns a column value as int64 if convertible.
func (r Row) Int64(col string) (int64, bool) {
	v, ok := r[col]
	if !ok || v == nil {
		return 0, false
	}
	switch t := v.(type) {
	case int64:
		return t, true
	case float64:
		return int64(t), true
	case json.Number:
		n, err := t.Int64()
		return n, err == nil
	default:
		return 0, false
	}
}

// ListTables returns table metadata using the pure-Go reader with sqlite3 CLI fallback.
func ListTables(dbPath string) ([]TableInfo, error) {
	tables, err := ListTablesPureGo(dbPath)
	if err == nil {
		return tables, nil
	}
	cliTables, cerr := listTablesCLI(dbPath)
	if cerr == nil {
		return cliTables, nil
	}
	return nil, fmt.Errorf("pure-go: %w; cli fallback: %v", err, cerr)
}

// ReadTableRows reads all rows of tableName using Tier 1 pure-Go read-only reader,
// falling back to Tier 2 `sqlite3 -readonly -json` with a 3s timeout when needed.
func ReadTableRows(dbPath, tableName string, limit int) ([]Row, error) {
	rows, err := ReadTableRowsPureGo(dbPath, tableName, limit)
	if err == nil {
		return rows, nil
	}
	cliRows, cerr := readTableRowsCLI(dbPath, tableName, limit)
	if cerr == nil {
		return cliRows, nil
	}
	return nil, fmt.Errorf("pure-go: %w; cli fallback: %v", err, cerr)
}

// DB holds an open read-only pure-Go SQLite database handle (including any WAL overlay).
// Call Close when finished to release the underlying file descriptor and WAL pages.
type DB struct {
	inner  *sqliteDB
	tables []TableInfo
}

// Open opens dbPath read-only purely in Go, loading any companion -wal overlay once.
func Open(dbPath string) (*DB, error) {
	inner, err := openDB(dbPath)
	if err != nil {
		return nil, err
	}
	return &DB{inner: inner}, nil
}

// Close releases the underlying file handle and cached WAL pages.
func (d *DB) Close() error {
	if d == nil || d.inner == nil {
		return nil
	}
	var err error
	if d.inner.file != nil {
		err = d.inner.file.Close()
		d.inner.file = nil
	}
	d.inner.walPages = nil
	d.tables = nil
	return err
}

// ListTables returns table metadata from sqlite_schema (cached on the DB handle).
func (d *DB) ListTables() ([]TableInfo, error) {
	if d == nil || d.inner == nil {
		return nil, errors.New("database is closed")
	}
	if d.tables == nil {
		tables, err := d.inner.readSchema()
		if err != nil {
			return nil, err
		}
		d.tables = tables
	}
	out := make([]TableInfo, len(d.tables))
	copy(out, d.tables)
	return out, nil
}

// ReadTableRows reads rows from tableName purely in Go without reopening the DB or WAL.
func (d *DB) ReadTableRows(tableName string, limit int) ([]Row, error) {
	if d == nil || d.inner == nil {
		return nil, errors.New("database is closed")
	}
	if d.tables == nil {
		tables, err := d.inner.readSchema()
		if err != nil {
			return nil, err
		}
		d.tables = tables
	}
	var target *TableInfo
	for i := range d.tables {
		if strings.EqualFold(d.tables[i].Name, tableName) {
			target = &d.tables[i]
			break
		}
	}
	if target == nil {
		return nil, fmt.Errorf("table %q not found", tableName)
	}
	if strings.Contains(strings.ToUpper(target.SQL), "WITHOUT ROWID") {
		return nil, errors.New("WITHOUT ROWID tables require sqlite3 fallback")
	}
	if strings.HasPrefix(strings.ToUpper(strings.TrimSpace(target.SQL)), "CREATE VIRTUAL TABLE") {
		return nil, errors.New("virtual tables require sqlite3 fallback")
	}

	rawRows, err := d.inner.readTableBTree(target.RootPage, limit)
	if err != nil {
		return nil, err
	}

	rows := make([]Row, 0, len(rawRows))
	for _, rr := range rawRows {
		row := make(Row, len(target.Columns)+1)
		for idx, col := range target.Columns {
			if idx < len(rr.values) {
				val := rr.values[idx]
				if val == nil && idx == target.PKColIdx {
					val = rr.rowid
				}
				row[col] = val
			} else if idx == target.PKColIdx {
				row[col] = rr.rowid
			} else {
				row[col] = nil
			}
		}
		if _, hasRowID := row["rowid"]; !hasRowID && len(target.Columns) == 0 {
			row["rowid"] = rr.rowid
		}
		rows = append(rows, row)
	}
	return rows, nil
}

// ListTablesPureGo reads sqlite_schema directly from page 1 (with optional WAL overlay).
func ListTablesPureGo(dbPath string) ([]TableInfo, error) {
	db, err := Open(dbPath)
	if err != nil {
		return nil, err
	}
	defer db.Close()
	return db.ListTables()
}

// ReadTableRowsPureGo reads rows from tableName purely in Go without CGO or sqlite3.
func ReadTableRowsPureGo(dbPath, tableName string, limit int) ([]Row, error) {
	db, err := Open(dbPath)
	if err != nil {
		return nil, err
	}
	defer db.Close()
	return db.ReadTableRows(tableName, limit)
}

type sqliteDB struct {
	file     *os.File
	fileSize int64
	pageSize int
	reserved int
	usable   int
	encoding uint32
	walPages map[uint32][]byte
}

func openDB(dbPath string) (*sqliteDB, error) {
	f, err := os.Open(dbPath)
	if err != nil {
		return nil, err
	}
	st, err := f.Stat()
	if err != nil {
		_ = f.Close()
		return nil, err
	}
	if st.Size() < 100 {
		_ = f.Close()
		return nil, errors.New("file too small to be a sqlite3 database")
	}
	hdr := make([]byte, 100)
	if _, err := f.ReadAt(hdr, 0); err != nil {
		_ = f.Close()
		return nil, err
	}
	if string(hdr[:16]) != sqliteMagic {
		_ = f.Close()
		return nil, errors.New("invalid sqlite3 header magic")
	}
	rawPageSize := int(binary.BigEndian.Uint16(hdr[16:18]))
	if rawPageSize == 1 {
		rawPageSize = 65536
	}
	if rawPageSize < 512 || rawPageSize > 65536 || (rawPageSize&(rawPageSize-1)) != 0 {
		_ = f.Close()
		return nil, fmt.Errorf("invalid sqlite page size: %d", rawPageSize)
	}
	reserved := int(hdr[20])
	usable := rawPageSize - reserved
	if usable < 480 {
		_ = f.Close()
		return nil, fmt.Errorf("invalid usable page size: %d", usable)
	}
	enc := binary.BigEndian.Uint32(hdr[56:60])
	if enc == 0 {
		enc = 1
	}
	db := &sqliteDB{
		file:     f,
		fileSize: st.Size(),
		pageSize: rawPageSize,
		reserved: reserved,
		usable:   usable,
		encoding: enc,
	}
	// Overlay committed WAL frames if a companion -wal file exists.
	db.walPages = readWALOverlay(dbPath+"-wal", rawPageSize)
	return db, nil
}

func (db *sqliteDB) close() {
	if db.file != nil {
		_ = db.file.Close()
	}
}

func (db *sqliteDB) readPage(pageNum uint32) ([]byte, error) {
	if pageNum == 0 {
		return nil, errors.New("invalid page number 0")
	}
	if data, ok := db.walPages[pageNum]; ok {
		return data, nil
	}
	off := int64(pageNum-1) * int64(db.pageSize)
	if off < 0 || off+int64(db.pageSize) > db.fileSize {
		// Allow short last page only if partial bytes exist; otherwise fail.
		if off >= db.fileSize {
			return nil, fmt.Errorf("page %d out of range", pageNum)
		}
		buf := make([]byte, db.pageSize)
		n, err := db.file.ReadAt(buf, off)
		if n == 0 && err != nil {
			return nil, err
		}
		return buf, nil
	}
	buf := make([]byte, db.pageSize)
	if _, err := db.file.ReadAt(buf, off); err != nil {
		return nil, err
	}
	return buf, nil
}

func readWALOverlay(walPath string, expectedPageSize int) map[uint32][]byte {
	f, err := os.Open(walPath)
	if err != nil {
		return nil
	}
	defer f.Close()

	st, err := f.Stat()
	if err != nil || st.Size() < 32 {
		return nil
	}

	r := bufio.NewReaderSize(f, 256*1024)
	var hdr [32]byte
	if _, err := io.ReadFull(r, hdr[:]); err != nil {
		return nil
	}
	magic := binary.BigEndian.Uint32(hdr[0:4])
	if magic != walMagicLE && magic != walMagicBE {
		return nil
	}
	walPageSize := int(binary.BigEndian.Uint32(hdr[8:12]))
	if walPageSize != expectedPageSize {
		return nil
	}
	salt1 := binary.BigEndian.Uint32(hdr[16:20])
	salt2 := binary.BigEndian.Uint32(hdr[20:24])

	committed := make(map[uint32][]byte)
	pending := make(map[uint32][]byte)
	var fh [24]byte
	var spare []byte

	for {
		if _, err := io.ReadFull(r, fh[:]); err != nil {
			break
		}
		pageNum := binary.BigEndian.Uint32(fh[0:4])
		dbSizeAfterCommit := binary.BigEndian.Uint32(fh[4:8])
		fsalt1 := binary.BigEndian.Uint32(fh[8:12])
		fsalt2 := binary.BigEndian.Uint32(fh[12:16])
		if fsalt1 != salt1 || fsalt2 != salt2 {
			// Reached frames from an older WAL generation.
			break
		}
		var pageData []byte
		if spare != nil {
			pageData = spare
			spare = nil
		} else {
			pageData = make([]byte, walPageSize)
		}
		if _, err := io.ReadFull(r, pageData); err != nil {
			break
		}
		if pageNum == 0 {
			spare = pageData
			continue
		}
		if prev, exists := pending[pageNum]; exists {
			spare = prev
		}
		pending[pageNum] = pageData
		if dbSizeAfterCommit > 0 {
			for p, b := range pending {
				committed[p] = b
			}
			for p := range committed {
				if p > dbSizeAfterCommit {
					delete(committed, p)
				}
			}
			clear(pending)
		}
	}
	if len(committed) == 0 {
		return nil
	}
	return committed
}

type rawRow struct {
	rowid  int64
	values []any
}

func (db *sqliteDB) readSchema() ([]TableInfo, error) {
	rows, err := db.readTableBTree(1, 0)
	if err != nil {
		return nil, err
	}
	tables := make([]TableInfo, 0)
	for _, r := range rows {
		if len(r.values) < 5 {
			continue
		}
		typ, _ := r.values[0].(string)
		if typ != "table" {
			continue
		}
		name, _ := r.values[1].(string)
		rootPage, ok := toUint32(r.values[3])
		if !ok || rootPage == 0 {
			continue
		}
		sqlStr, _ := r.values[4].(string)
		cols, pkIdx := parseCreateTableColumns(sqlStr)
		tables = append(tables, TableInfo{
			Name:     name,
			RootPage: rootPage,
			SQL:      sqlStr,
			Columns:  cols,
			PKColIdx: pkIdx,
		})
	}
	return tables, nil
}

func (db *sqliteDB) readTableBTree(rootPage uint32, limit int) ([]rawRow, error) {
	var out []rawRow
	visited := make(map[uint32]bool)
	err := db.walkTablePage(rootPage, 0, visited, limit, &out)
	if err != nil {
		return nil, err
	}
	return out, nil
}

func (db *sqliteDB) walkTablePage(pageNum uint32, depth int, visited map[uint32]bool, limit int, out *[]rawRow) error {
	if limit > 0 && len(*out) >= limit {
		return nil
	}
	if depth > maxTreeDepth {
		return errors.New("btree max depth exceeded")
	}
	if visited[pageNum] {
		return fmt.Errorf("btree cycle detected at page %d", pageNum)
	}
	visited[pageNum] = true

	page, err := db.readPage(pageNum)
	if err != nil {
		return err
	}
	hdrOff := 0
	if pageNum == 1 {
		hdrOff = 100
	}
	if hdrOff+8 > len(page) {
		return fmt.Errorf("page %d truncated header", pageNum)
	}

	pageType := page[hdrOff]
	cellCount := int(binary.BigEndian.Uint16(page[hdrOff+3 : hdrOff+5]))

	switch pageType {
	case 0x05: // Table B-Tree interior page
		if hdrOff+12 > len(page) {
			return fmt.Errorf("interior page %d truncated", pageNum)
		}
		rightMost := binary.BigEndian.Uint32(page[hdrOff+8 : hdrOff+12])
		ptrStart := hdrOff + 12
		for i := 0; i < cellCount; i++ {
			if limit > 0 && len(*out) >= limit {
				return nil
			}
			if ptrStart+2*i+2 > len(page) {
				return fmt.Errorf("interior cell ptr out of bounds on page %d", pageNum)
			}
			cellOff := int(binary.BigEndian.Uint16(page[ptrStart+2*i : ptrStart+2*i+2]))
			if cellOff+4 > len(page) {
				return fmt.Errorf("interior cell out of bounds on page %d", pageNum)
			}
			leftChild := binary.BigEndian.Uint32(page[cellOff : cellOff+4])
			if err := db.walkTablePage(leftChild, depth+1, visited, limit, out); err != nil {
				return err
			}
		}
		if rightMost != 0 && (limit <= 0 || len(*out) < limit) {
			if err := db.walkTablePage(rightMost, depth+1, visited, limit, out); err != nil {
				return err
			}
		}
		return nil

	case 0x0d: // Table B-Tree leaf page
		ptrStart := hdrOff + 8
		for i := 0; i < cellCount; i++ {
			if limit > 0 && len(*out) >= limit {
				return nil
			}
			if ptrStart+2*i+2 > len(page) {
				return fmt.Errorf("leaf cell ptr out of bounds on page %d", pageNum)
			}
			cellOff := int(binary.BigEndian.Uint16(page[ptrStart+2*i : ptrStart+2*i+2]))
			if cellOff >= len(page) {
				return fmt.Errorf("leaf cell out of bounds on page %d", pageNum)
			}
			payloadLen, n1 := readVarint(page[cellOff:])
			if n1 <= 0 {
				return fmt.Errorf("bad payload varint on page %d", pageNum)
			}
			rowidU, n2 := readVarint(page[cellOff+n1:])
			if n2 <= 0 {
				return fmt.Errorf("bad rowid varint on page %d", pageNum)
			}
			payloadStart := cellOff + n1 + n2
			payload, err := db.readLeafPayload(page, payloadStart, int64(payloadLen))
			if err != nil {
				return err
			}
			vals, err := decodeRecord(payload, db.encoding)
			if err != nil {
				return err
			}
			*out = append(*out, rawRow{rowid: int64(rowidU), values: vals})
		}
		return nil

	default:
		return fmt.Errorf("unexpected table btree page type 0x%02x on page %d", pageType, pageNum)
	}
}

func (db *sqliteDB) readLeafPayload(page []byte, start int, totalLen int64) ([]byte, error) {
	if totalLen < 0 {
		return nil, errors.New("negative payload length")
	}
	u := int64(db.usable)
	maxLocal := u - 35
	minLocal := ((u - 12) * 32 / 255) - 23

	localLen := totalLen
	needsOverflow := false
	if totalLen > maxLocal {
		needsOverflow = true
		k := minLocal + ((totalLen - minLocal) % (u - 4))
		if k <= maxLocal {
			localLen = k
		} else {
			localLen = minLocal
		}
	}

	if start < 0 || int64(start)+localLen > int64(len(page)) {
		return nil, errors.New("leaf payload exceeds page bounds")
	}

	if !needsOverflow {
		out := make([]byte, localLen)
		copy(out, page[start:start+int(localLen)])
		return out, nil
	}

	out := make([]byte, 0, totalLen)
	out = append(out, page[start:start+int(localLen)]...)
	ovfPtrOff := start + int(localLen)
	if ovfPtrOff+4 > len(page) {
		return nil, errors.New("overflow pointer out of bounds")
	}
	nextPage := binary.BigEndian.Uint32(page[ovfPtrOff : ovfPtrOff+4])
	seen := make(map[uint32]bool)
	remaining := totalLen - localLen
	maxPerPage := int64(db.usable - 4)

	for remaining > 0 && nextPage != 0 {
		if seen[nextPage] {
			return nil, errors.New("overflow page cycle detected")
		}
		seen[nextPage] = true
		ovfPage, err := db.readPage(nextPage)
		if err != nil {
			return nil, err
		}
		if len(ovfPage) < 4 {
			return nil, errors.New("truncated overflow page")
		}
		following := binary.BigEndian.Uint32(ovfPage[0:4])
		take := remaining
		if take > maxPerPage {
			take = maxPerPage
		}
		if 4+int(take) > len(ovfPage) {
			return nil, errors.New("overflow page data out of bounds")
		}
		out = append(out, ovfPage[4:4+int(take)]...)
		remaining -= take
		nextPage = following
	}
	if remaining > 0 {
		return nil, errors.New("overflow chain ended prematurely")
	}
	return out, nil
}

func decodeRecord(payload []byte, encoding uint32) ([]any, error) {
	if len(payload) == 0 {
		return nil, nil
	}
	hdrSize, n := readVarint(payload)
	if n <= 0 || hdrSize > uint64(len(payload)) {
		return nil, errors.New("invalid record header size")
	}
	pos := n
	var serialTypes []uint64
	for pos < int(hdrSize) {
		st, sn := readVarint(payload[pos:int(hdrSize)])
		if sn <= 0 {
			return nil, errors.New("invalid serial type varint")
		}
		serialTypes = append(serialTypes, st)
		pos += sn
	}

	bodyPos := int(hdrSize)
	vals := make([]any, len(serialTypes))
	for i, st := range serialTypes {
		switch {
		case st == 0:
			vals[i] = nil
		case st == 1:
			if bodyPos+1 > len(payload) {
				return nil, errors.New("truncated int8")
			}
			vals[i] = int64(int8(payload[bodyPos]))
			bodyPos++
		case st == 2:
			if bodyPos+2 > len(payload) {
				return nil, errors.New("truncated int16")
			}
			vals[i] = int64(int16(binary.BigEndian.Uint16(payload[bodyPos : bodyPos+2])))
			bodyPos += 2
		case st == 3:
			if bodyPos+3 > len(payload) {
				return nil, errors.New("truncated int24")
			}
			v := int32(payload[bodyPos])<<24 | int32(payload[bodyPos+1])<<16 | int32(payload[bodyPos+2])<<8
			vals[i] = int64(v >> 8)
			bodyPos += 3
		case st == 4:
			if bodyPos+4 > len(payload) {
				return nil, errors.New("truncated int32")
			}
			vals[i] = int64(int32(binary.BigEndian.Uint32(payload[bodyPos : bodyPos+4])))
			bodyPos += 4
		case st == 5:
			if bodyPos+6 > len(payload) {
				return nil, errors.New("truncated int48")
			}
			v := uint64(payload[bodyPos])<<40 |
				uint64(payload[bodyPos+1])<<32 |
				uint64(payload[bodyPos+2])<<24 |
				uint64(payload[bodyPos+3])<<16 |
				uint64(payload[bodyPos+4])<<8 |
				uint64(payload[bodyPos+5])
			if v&(1<<47) != 0 {
				v |= 0xffff000000000000
			}
			vals[i] = int64(v)
			bodyPos += 6
		case st == 6:
			if bodyPos+8 > len(payload) {
				return nil, errors.New("truncated int64")
			}
			vals[i] = int64(binary.BigEndian.Uint64(payload[bodyPos : bodyPos+8]))
			bodyPos += 8
		case st == 7:
			if bodyPos+8 > len(payload) {
				return nil, errors.New("truncated float64")
			}
			bits := binary.BigEndian.Uint64(payload[bodyPos : bodyPos+8])
			vals[i] = math.Float64frombits(bits)
			bodyPos += 8
		case st == 8:
			vals[i] = int64(0)
		case st == 9:
			vals[i] = int64(1)
		case st == 10 || st == 11:
			vals[i] = nil
		case st >= 12 && st%2 == 0:
			size := int((st - 12) / 2)
			if bodyPos+size > len(payload) {
				return nil, errors.New("truncated blob")
			}
			b := make([]byte, size)
			copy(b, payload[bodyPos:bodyPos+size])
			vals[i] = b
			bodyPos += size
		case st >= 13 && st%2 == 1:
			size := int((st - 13) / 2)
			if bodyPos+size > len(payload) {
				return nil, errors.New("truncated text")
			}
			vals[i] = decodeText(payload[bodyPos:bodyPos+size], encoding)
			bodyPos += size
		}
	}
	return vals, nil
}

func decodeText(b []byte, encoding uint32) string {
	switch encoding {
	case 2: // UTF-16LE
		return decodeUTF16(b, binary.LittleEndian)
	case 3: // UTF-16BE
		return decodeUTF16(b, binary.BigEndian)
	default: // UTF-8
		return string(b)
	}
}

func decodeUTF16(b []byte, order binary.ByteOrder) string {
	if len(b) < 2 {
		return ""
	}
	u := make([]uint16, len(b)/2)
	for i := range u {
		u[i] = order.Uint16(b[2*i : 2*i+2])
	}
	return string(utf16.Decode(u))
}

// readVarint decodes a SQLite Huffman big-endian varint (1..9 bytes).
func readVarint(b []byte) (uint64, int) {
	if len(b) == 0 {
		return 0, 0
	}
	var v uint64
	for i := 0; i < 9 && i < len(b); i++ {
		c := b[i]
		if i == 8 {
			v = (v << 8) | uint64(c)
			return v, 9
		}
		v = (v << 7) | uint64(c&0x7f)
		if c&0x80 == 0 {
			return v, i + 1
		}
	}
	return 0, 0
}

func toUint32(v any) (uint32, bool) {
	switch n := v.(type) {
	case int64:
		if n >= 0 {
			return uint32(n), true
		}
	case uint64:
		return uint32(n), true
	}
	return 0, false
}

// parseCreateTableColumns extracts column names and identifies any INTEGER PRIMARY KEY column.
func parseCreateTableColumns(ddl string) ([]string, int) {
	start := strings.IndexByte(ddl, '(')
	end := strings.LastIndexByte(ddl, ')')
	if start < 0 || end <= start {
		return nil, -1
	}
	body := ddl[start+1 : end]
	parts := splitTopLevelCSV(body)
	cols := make([]string, 0, len(parts))
	pkIdx := -1
	for _, raw := range parts {
		def := strings.TrimSpace(raw)
		if def == "" {
			continue
		}
		upper := strings.ToUpper(def)
		if strings.HasPrefix(upper, "PRIMARY KEY") ||
			strings.HasPrefix(upper, "UNIQUE") ||
			strings.HasPrefix(upper, "CHECK") ||
			strings.HasPrefix(upper, "FOREIGN KEY") ||
			strings.HasPrefix(upper, "CONSTRAINT") {
			continue
		}
		name, rest := extractFirstIdent(def)
		if name == "" {
			continue
		}
		restUpper := strings.ToUpper(rest)
		if strings.Contains(restUpper, "INTEGER") && strings.Contains(restUpper, "PRIMARY KEY") && !strings.Contains(restUpper, "DESC") {
			pkIdx = len(cols)
		}
		cols = append(cols, name)
	}
	return cols, pkIdx
}

func splitTopLevelCSV(s string) []string {
	var parts []string
	var cur strings.Builder
	depth := 0
	var quote byte
	for i := 0; i < len(s); i++ {
		c := s[i]
		if quote != 0 {
			cur.WriteByte(c)
			if c == quote {
				if i+1 < len(s) && s[i+1] == quote {
					cur.WriteByte(s[i+1])
					i++
				} else {
					quote = 0
				}
			}
			continue
		}
		switch c {
		case '\'', '"', '`':
			quote = c
			cur.WriteByte(c)
		case '[':
			depth++
			cur.WriteByte(c)
		case ']':
			if depth > 0 {
				depth--
			}
			cur.WriteByte(c)
		case '(':
			depth++
			cur.WriteByte(c)
		case ')':
			if depth > 0 {
				depth--
			}
			cur.WriteByte(c)
		case ',':
			if depth == 0 {
				parts = append(parts, cur.String())
				cur.Reset()
			} else {
				cur.WriteByte(c)
			}
		default:
			cur.WriteByte(c)
		}
	}
	if cur.Len() > 0 {
		parts = append(parts, cur.String())
	}
	return parts
}

func extractFirstIdent(def string) (string, string) {
	def = strings.TrimSpace(def)
	if def == "" {
		return "", ""
	}
	first := def[0]
	if first == '"' || first == '`' || first == '[' {
		endChar := first
		if first == '[' {
			endChar = ']'
		}
		end := strings.IndexByte(def[1:], endChar)
		if end >= 0 {
			return def[1 : 1+end], strings.TrimSpace(def[2+end:])
		}
	}
	idx := strings.IndexAny(def, " \t\r\n(")
	if idx < 0 {
		return def, ""
	}
	return def[:idx], strings.TrimSpace(def[idx:])
}

// Tier 2 fallback using `sqlite3 -readonly -json` with a 3-second timeout.
func listTablesCLI(dbPath string) ([]TableInfo, error) {
	sqliteBin, err := exec.LookPath("sqlite3")
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, sqliteBin, "-readonly", "-json", dbPath,
		"SELECT name, rootpage, sql FROM sqlite_schema WHERE type='table' AND name NOT LIKE 'sqlite_%';")
	hideWindow(cmd)
	out, err := cmd.Output()
	if err != nil {
		return nil, err
	}
	if len(bytes.TrimSpace(out)) == 0 {
		return []TableInfo{}, nil
	}
	var raw []struct {
		Name     string `json:"name"`
		RootPage uint32 `json:"rootpage"`
		SQL      string `json:"sql"`
	}
	if err := json.Unmarshal(out, &raw); err != nil {
		return nil, err
	}
	tables := make([]TableInfo, 0, len(raw))
	for _, t := range raw {
		cols, pk := parseCreateTableColumns(t.SQL)
		tables = append(tables, TableInfo{
			Name:     t.Name,
			RootPage: t.RootPage,
			SQL:      t.SQL,
			Columns:  cols,
			PKColIdx: pk,
		})
	}
	return tables, nil
}

func readTableRowsCLI(dbPath, tableName string, limit int) ([]Row, error) {
	sqliteBin, err := exec.LookPath("sqlite3")
	if err != nil {
		return nil, err
	}
	escaped := strings.ReplaceAll(tableName, `"`, `""`)
	query := fmt.Sprintf(`SELECT * FROM "%s"`, escaped)
	if limit > 0 {
		query += fmt.Sprintf(" LIMIT %d", limit)
	}
	query += ";"

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, sqliteBin, "-readonly", "-json", dbPath, query)
	hideWindow(cmd)
	out, err := cmd.Output()
	if err != nil {
		return nil, err
	}
	trimmed := bytes.TrimSpace(out)
	if len(trimmed) == 0 {
		return []Row{}, nil
	}
	var rows []Row
	if err := json.Unmarshal(trimmed, &rows); err != nil {
		return nil, err
	}
	return rows, nil
}
