// SPDX-License-Identifier: MIT
package protocol

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

const (
	identityFileName = "node_identity.json"
	ticketFileName   = "pair_ticket.json"
	mastersFileName  = "authorized_masters.json"
)

// NodeIdentity stores the node's persistent Ed25519 identity.
type NodeIdentity struct {
	NodeID       string `json:"node_id"`
	NodeName     string `json:"node_name"`
	Platform     string `json:"platform"`
	PublicKeyB64 string `json:"pub_key"`
	PrivKeyB64   string `json:"priv_key"`
	CreatedAtMs  int64  `json:"created_at_ms"`
}

// PublicKey decodes and validates the 32-byte Ed25519 public key.
func (id *NodeIdentity) PublicKey() (ed25519.PublicKey, error) {
	b, err := base64.StdEncoding.DecodeString(id.PublicKeyB64)
	if err != nil {
		return nil, fmt.Errorf("decode node public key: %w", err)
	}
	if len(b) != ed25519.PublicKeySize {
		return nil, fmt.Errorf("invalid node public key length: %d", len(b))
	}
	return ed25519.PublicKey(b), nil
}

// PrivateKey decodes and validates the 64-byte Ed25519 private key.
func (id *NodeIdentity) PrivateKey() (ed25519.PrivateKey, error) {
	b, err := base64.StdEncoding.DecodeString(id.PrivKeyB64)
	if err != nil {
		return nil, fmt.Errorf("decode node private key: %w", err)
	}
	if len(b) != ed25519.PrivateKeySize {
		return nil, fmt.Errorf("invalid node private key length: %d", len(b))
	}
	return ed25519.PrivateKey(b), nil
}

// Fingerprint returns the first 16 bytes of SHA-256(pubKey) as 32 lowercase hex chars.
func Fingerprint(pub ed25519.PublicKey) string {
	sum := sha256.Sum256(pub)
	return hex.EncodeToString(sum[:16])
}

// PairTicket represents an active, single-use pairing code ticket.
type PairTicket struct {
	Code           string `json:"code"`
	Host           string `json:"host"`
	CreatedAtMs    int64  `json:"created_at_ms"`
	ExpiresAtMs    int64  `json:"expires_at_ms"`
	FailedAttempts int    `json:"failed_attempts"`
}

// IsActive returns true if the ticket is unexpired and below max attempts.
func (t *PairTicket) IsActive(nowMs int64) bool {
	if t == nil || t.Code == "" {
		return false
	}
	return nowMs <= t.ExpiresAtMs && t.FailedAttempts < MaxPairAttempts
}

// AuthorizedMaster represents a paired master controller allowed to query sessions.
type AuthorizedMaster struct {
	MasterID     string `json:"master_id"`
	MasterName   string `json:"master_name"`
	MasterPubKey string `json:"master_pub_key"`
	Fingerprint  string `json:"fp"`
	PairedAtMs   int64  `json:"paired_at_ms"`
}

// PublicKey decodes and validates the master's Ed25519 public key.
func (m AuthorizedMaster) PublicKey() (ed25519.PublicKey, error) {
	b, err := base64.StdEncoding.DecodeString(m.MasterPubKey)
	if err != nil {
		return nil, err
	}
	if len(b) != ed25519.PublicKeySize {
		return nil, fmt.Errorf("invalid master public key length: %d", len(b))
	}
	return ed25519.PublicKey(b), nil
}

// DefaultDataDir returns the OS-appropriate default directory for prism-node state.
func DefaultDataDir() string {
	home, err := os.UserHomeDir()
	if err != nil {
		home = "."
	}
	switch runtime.GOOS {
	case "darwin":
		return filepath.Join(home, "Library", "Application Support", "PrismNode")
	case "windows":
		if appData := os.Getenv("APPDATA"); appData != "" {
			return filepath.Join(appData, "PrismNode")
		}
		return filepath.Join(home, "AppData", "Roaming", "PrismNode")
	default:
		if xdg := os.Getenv("XDG_DATA_HOME"); xdg != "" {
			return filepath.Join(xdg, "prism-node")
		}
		return filepath.Join(home, ".local", "share", "prism-node")
	}
}

// DefaultNodeName returns a human-readable machine name.
func DefaultNodeName() string {
	h, err := os.Hostname()
	if err != nil || strings.TrimSpace(h) == "" {
		return "prism-node"
	}
	return strings.TrimSuffix(strings.TrimSpace(h), ".local")
}

// LoadOrCreateIdentity loads node_identity.json or generates and persists a new Ed25519 identity.
func LoadOrCreateIdentity(dataDir string) (*NodeIdentity, error) {
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return nil, err
	}
	p := filepath.Join(dataDir, identityFileName)
	data, err := os.ReadFile(p)
	if err == nil {
		var id NodeIdentity
		if uerr := json.Unmarshal(data, &id); uerr == nil {
			if pub, perr := id.PublicKey(); perr == nil {
				if _, kerr := id.PrivateKey(); kerr == nil {
					if id.NodeID == "" {
						id.NodeID = Fingerprint(pub)
					}
					if id.NodeName == "" {
						id.NodeName = DefaultNodeName()
					}
					id.Platform = CanonicalPlatform()
					return &id, nil
				}
			}
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}

	pub, priv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return nil, fmt.Errorf("generate ed25519 key: %w", err)
	}
	id := &NodeIdentity{
		NodeID:       Fingerprint(pub),
		NodeName:     DefaultNodeName(),
		Platform:     CanonicalPlatform(),
		PublicKeyB64: base64.StdEncoding.EncodeToString(pub),
		PrivKeyB64:   base64.StdEncoding.EncodeToString(priv),
		CreatedAtMs:  time.Now().UnixMilli(),
	}
	if err := writeJSONSecure(p, id); err != nil {
		return nil, err
	}
	return id, nil
}

// UpdateNodeName persists a new display name in node_identity.json.
func UpdateNodeName(dataDir, newName string) (*NodeIdentity, error) {
	id, err := LoadOrCreateIdentity(dataDir)
	if err != nil {
		return nil, err
	}
	cleaned := strings.TrimSpace(newName)
	if cleaned == "" {
		cleaned = DefaultNodeName()
	}
	id.NodeName = cleaned
	if err := writeJSONSecure(filepath.Join(dataDir, identityFileName), id); err != nil {
		return nil, err
	}
	return id, nil
}

// GeneratePairCode returns a cryptographically random 6-digit numeric string.
func GeneratePairCode() (string, error) {
	n, err := rand.Int(rand.Reader, big.NewInt(1_000_000))
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%06d", n.Int64()), nil
}

// CreatePairTicket generates and saves pair_ticket.json (0600).
func CreatePairTicket(dataDir, host string, ttlSeconds int) (*PairTicket, error) {
	if ttlSeconds <= 0 {
		ttlSeconds = DefaultPairTTL
	}
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return nil, err
	}
	code, err := GeneratePairCode()
	if err != nil {
		return nil, err
	}
	now := time.Now().UnixMilli()
	ticket := &PairTicket{
		Code:           code,
		Host:           host,
		CreatedAtMs:    now,
		ExpiresAtMs:    now + int64(ttlSeconds)*1000,
		FailedAttempts: 0,
	}
	if err := writeJSONSecure(filepath.Join(dataDir, ticketFileName), ticket); err != nil {
		return nil, err
	}
	return ticket, nil
}

// LoadPairTicket loads pair_ticket.json if present.
func LoadPairTicket(dataDir string) (*PairTicket, error) {
	p := filepath.Join(dataDir, ticketFileName)
	data, err := os.ReadFile(p)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return nil, nil
		}
		return nil, err
	}
	var t PairTicket
	if err := json.Unmarshal(data, &t); err != nil {
		return nil, nil
	}
	return &t, nil
}

// SavePairTicket persists pair_ticket.json (0600).
func SavePairTicket(dataDir string, ticket *PairTicket) error {
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return err
	}
	return writeJSONSecure(filepath.Join(dataDir, ticketFileName), ticket)
}

// DeletePairTicket removes pair_ticket.json if present.
func DeletePairTicket(dataDir string) error {
	err := os.Remove(filepath.Join(dataDir, ticketFileName))
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

// LoadAuthorizedMasters loads authorized_masters.json; returns empty slice if absent.
func LoadAuthorizedMasters(dataDir string) ([]AuthorizedMaster, error) {
	p := filepath.Join(dataDir, mastersFileName)
	data, err := os.ReadFile(p)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return []AuthorizedMaster{}, nil
		}
		return nil, err
	}
	var list []AuthorizedMaster
	if err := json.Unmarshal(data, &list); err != nil {
		return nil, err
	}
	if list == nil {
		list = []AuthorizedMaster{}
	}
	return list, nil
}

// SaveAuthorizedMasters writes authorized_masters.json (0600).
func SaveAuthorizedMasters(dataDir string, list []AuthorizedMaster) error {
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return err
	}
	if list == nil {
		list = []AuthorizedMaster{}
	}
	return writeJSONSecure(filepath.Join(dataDir, mastersFileName), list)
}

// UpsertAuthorizedMaster inserts or updates a master entry in authorized_masters.json.
func UpsertAuthorizedMaster(dataDir string, master AuthorizedMaster) error {
	list, err := LoadAuthorizedMasters(dataDir)
	if err != nil {
		return err
	}
	replaced := false
	for i := range list {
		if list[i].MasterID == master.MasterID {
			list[i] = master
			replaced = true
			break
		}
	}
	if !replaced {
		list = append(list, master)
	}
	return SaveAuthorizedMasters(dataDir, list)
}

// RevokeMaster removes a single master ID or all masters when all is true.
// Returns the number of removed entries.
func RevokeMaster(dataDir, masterID string, all bool) (int, error) {
	if all {
		list, err := LoadAuthorizedMasters(dataDir)
		if err != nil {
			return 0, err
		}
		n := len(list)
		if err := SaveAuthorizedMasters(dataDir, []AuthorizedMaster{}); err != nil {
			return 0, err
		}
		return n, nil
	}
	list, err := LoadAuthorizedMasters(dataDir)
	if err != nil {
		return 0, err
	}
	kept := make([]AuthorizedMaster, 0, len(list))
	removed := 0
	for _, m := range list {
		if m.MasterID == masterID {
			removed++
			continue
		}
		kept = append(kept, m)
	}
	if removed > 0 {
		if err := SaveAuthorizedMasters(dataDir, kept); err != nil {
			return 0, err
		}
	}
	return removed, nil
}

// BuildPairRequestMessage builds the exact bytes signed by MasterPriv on /v1/pair/exchange.
func BuildPairRequestMessage(nodeID, code string, timestampMs int64) []byte {
	return []byte("prism-pair:v1:" + nodeID + ":" + code + ":" + strconv.FormatInt(timestampMs, 10))
}

// BuildPairResponseMessage builds the exact bytes signed by NodePriv on /v1/pair/exchange.
func BuildPairResponseMessage(masterID, code string, timestampMs int64) []byte {
	return []byte("prism-paired:v1:" + masterID + ":" + code + ":" + strconv.FormatInt(timestampMs, 10))
}

// BuildAuthCanonicalString builds the exact canonical string signed for /v1/sessions/* requests.
func BuildAuthCanonicalString(method, requestTarget, timestamp, nonce string) string {
	return "prism-auth:v1\n" + strings.ToUpper(method) + "\n" + requestTarget + "\n" + timestamp + "\n" + nonce
}

// ConstantTimeCodeEqual compares two pairing codes in constant time.
func ConstantTimeCodeEqual(a, b string) bool {
	if len(a) != len(b) {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}

// BuildPairingURI constructs the frozen PrismSessionSync v1 pairing URI.
func BuildPairingURI(hostPort, nodeID, nodeName, platform, fp, code string) string {
	encodedName := strings.ReplaceAll(url.QueryEscape(nodeName), "+", "%20")
	return fmt.Sprintf(
		"prism-node://pair?host=%s&id=%s&name=%s&os=%s&fp=%s&code=%s",
		url.QueryEscape(hostPort),
		url.QueryEscape(nodeID),
		encodedName,
		url.QueryEscape(platform),
		url.QueryEscape(fp),
		url.QueryEscape(code),
	)
}

func writeJSONSecure(path string, v any) error {
	data, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	data = append(data, '\n')
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	if err := os.Chmod(tmp, 0o600); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	return nil
}
