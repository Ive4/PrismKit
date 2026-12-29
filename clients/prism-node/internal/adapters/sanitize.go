// SPDX-License-Identifier: MIT
package adapters

import (
	"fmt"
	"regexp"
	"strings"
)

var (
	reSystemMsgBlock = regexp.MustCompile(`(?s)<SYSTEM_MESSAGE>.*?</SYSTEM_MESSAGE>`)
	reDataImageURI   = regexp.MustCompile(`data:image/[a-zA-Z0-9.+-]+;base64,[A-Za-z0-9+/=_\r\n]{64,}`)
	reLongBase64Run  = regexp.MustCompile(`[A-Za-z0-9+/]{257,}={0,2}`)

	rePEMPrivateKey = regexp.MustCompile(`(?s)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?-----END [A-Z0-9 ]*PRIVATE KEY-----`)
	reOpenAIKey     = regexp.MustCompile(`sk-[A-Za-z0-9_-]{16,}`)
	reGitHubPAT     = regexp.MustCompile(`ghp_[A-Za-z0-9]{20,}`)
	reGitHubFine    = regexp.MustCompile(`github_pat_[A-Za-z0-9_]{20,}`)
	reAWSAccessKey  = regexp.MustCompile(`AKIA[0-9A-Z]{16}`)
	reSlackToken    = regexp.MustCompile(`xox[baprs]-[A-Za-z0-9-]{16,}`)
	reGoogleAPIKey  = regexp.MustCompile(`AIza[0-9A-Za-z_-]{35}`)
	reGitLabPAT     = regexp.MustCompile(`glpat-[A-Za-z0-9_-]{20,}`)
	reHFToken       = regexp.MustCompile(`hf_[A-Za-z0-9]{20,}`)
	reNPMToken      = regexp.MustCompile(`npm_[A-Za-z0-9]{20,}`)
	reBearerToken   = regexp.MustCompile(`(?i)(Bearer\s+)[A-Za-z0-9._~+/=-]{20,}`)
	reKeyValueSec   = regexp.MustCompile(`(?i)((?:api[_-]?key|secret|token|password)\s*[:=]\s*["']?)[A-Za-z0-9._/+=-]{16,}`)
)

const (
	maxTurnTextChars = 8000
	collapseLinesMin = 120
	collapseCharsMin = 4000
)

// SanitizeText collapses noise blocks/base64 blobs and masks API secrets.
func SanitizeText(raw string, redactSecrets bool) string {
	if raw == "" {
		return ""
	}
	s := reSystemMsgBlock.ReplaceAllStringFunc(raw, func(m string) string {
		return fmt.Sprintf("[Tool output collapsed: %d chars]", len(m))
	})
	s = reDataImageURI.ReplaceAllStringFunc(s, func(m string) string {
		return fmt.Sprintf("[Tool output collapsed: %d chars]", len(m))
	})
	s = reLongBase64Run.ReplaceAllStringFunc(s, func(m string) string {
		// Avoid collapsing ordinary long URLs or hyphenated paths.
		if strings.Contains(m, "/") && strings.Count(m, "/") > len(m)/12 && len(m) < 600 {
			return m
		}
		return fmt.Sprintf("[Tool output collapsed: %d chars]", len(m))
	})

	if strings.Count(s, "\n") >= collapseLinesMin || len(s) >= collapseCharsMin {
		s = collapseLargeOutput(s)
	}

	if redactSecrets {
		s = RedactSecrets(s)
	}
	return strings.TrimSpace(s)
}

func collapseLargeOutput(s string) string {
	lines := strings.Split(s, "\n")
	if len(lines) >= collapseLinesMin {
		head := strings.Join(lines[:20], "\n")
		tail := strings.Join(lines[len(lines)-10:], "\n")
		collapsedLen := len(s) - len(head) - len(tail)
		if collapsedLen > 0 {
			return head + fmt.Sprintf("\n[Tool output collapsed: %d chars]\n", collapsedLen) + tail
		}
	}
	if len(s) > maxTurnTextChars {
		runes := []rune(s)
		keepHead := 4000
		keepTail := 1000
		if keepHead+keepTail < len(runes) {
			headStr := string(runes[:keepHead])
			tailStr := string(runes[len(runes)-keepTail:])
			collapsedLen := len(runes) - keepHead - keepTail
			return headStr + fmt.Sprintf("\n[Tool output collapsed: %d chars]\n", collapsedLen) + tailStr
		}
	}
	return s
}

// RedactSecrets masks known API key formats and secret key/value assignments.
func RedactSecrets(s string) string {
	s = rePEMPrivateKey.ReplaceAllString(s, "[PRIVATE KEY ***REDACTED***]")
	s = reOpenAIKey.ReplaceAllString(s, "sk-***REDACTED***")
	s = reGitHubPAT.ReplaceAllString(s, "ghp_***REDACTED***")
	s = reGitHubFine.ReplaceAllString(s, "github_pat_***REDACTED***")
	s = reAWSAccessKey.ReplaceAllString(s, "AKIA***REDACTED***")
	s = reGoogleAPIKey.ReplaceAllString(s, "AIza***REDACTED***")
	s = reGitLabPAT.ReplaceAllString(s, "glpat-***REDACTED***")
	s = reHFToken.ReplaceAllString(s, "hf_***REDACTED***")
	s = reNPMToken.ReplaceAllString(s, "npm_***REDACTED***")
	s = reSlackToken.ReplaceAllStringFunc(s, func(m string) string {
		if idx := strings.IndexByte(m, '-'); idx > 0 {
			return m[:idx+1] + "***REDACTED***"
		}
		return "xox-***REDACTED***"
	})
	s = reBearerToken.ReplaceAllStringFunc(s, func(m string) string {
		return "Bearer ***REDACTED***"
	})
	s = reKeyValueSec.ReplaceAllString(s, "${1}***REDACTED***")
	return s
}
