// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package tui

import (
	"fmt"
	"path/filepath"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"charm.land/lipgloss/v2"
)

// sanitizeUntrusted strips ANSI escape sequences and non-printable control bytes
// from untrusted transcript/tool payloads while keeping newlines and tabs readable.
func sanitizeUntrusted(s string) string {
	if s == "" {
		return ""
	}
	var b strings.Builder
	b.Grow(len(s))
	for i := 0; i < len(s); {
		c := s[i]
		if c == '\x1b' {
			// Skip CSI (\x1b[...final) or OSC (\x1b]...BEL/ST) or 2-byte escape.
			i++
			if i >= len(s) {
				break
			}
			switch s[i] {
			case '[':
				i++
				for i < len(s) {
					ch := s[i]
					i++
					if ch >= 0x40 && ch <= 0x7e {
						break
					}
				}
			case ']':
				i++
				for i < len(s) {
					if s[i] == '\a' {
						i++
						break
					}
					if s[i] == '\x1b' && i+1 < len(s) && s[i+1] == '\\' {
						i += 2
						break
					}
					i++
				}
			default:
				i++
			}
			continue
		}
		if c == '\r' {
			i++
			continue
		}
		if c == '\t' {
			b.WriteString("  ")
			i++
			continue
		}
		if c == '\n' {
			b.WriteByte('\n')
			i++
			continue
		}
		r, size := utf8.DecodeRuneInString(s[i:])
		if r == utf8.RuneError && size == 1 {
			i++
			continue
		}
		if unicode.IsControl(r) {
			i += size
			continue
		}
		b.WriteRune(r)
		i += size
	}
	return b.String()
}

// singleLine collapses newlines and excess whitespace into one calm readable line.
func singleLine(s string) string {
	clean := sanitizeUntrusted(s)
	fields := strings.Fields(clean)
	return strings.Join(fields, " ")
}

// truncateWidth truncates a plain string to at most maxWidth terminal cells,
// appending an ellipsis when truncated.
func truncateWidth(s string, maxWidth int) string {
	if maxWidth <= 0 {
		return ""
	}
	if lipgloss.Width(s) <= maxWidth {
		return s
	}
	if maxWidth == 1 {
		return "…"
	}
	target := maxWidth - 1
	var b strings.Builder
	w := 0
	for _, r := range s {
		rw := lipgloss.Width(string(r))
		if w+rw > target {
			break
		}
		b.WriteRune(r)
		w += rw
	}
	b.WriteRune('…')
	return b.String()
}

// padRight pads a styled string on the right with spaces up to target width.
func padRight(s string, width int) string {
	w := lipgloss.Width(s)
	if w >= width {
		return s
	}
	return s + strings.Repeat(" ", width-w)
}

// horizontalRule draws a quiet hairline rule of exact width.
func horizontalRule(t Theme, width int) string {
	if width <= 0 {
		return ""
	}
	return t.Hairline.Render(strings.Repeat("─", width))
}

// renderSnippet highlights FTS5 «...» match tokens cleanly inside maxWidth.
func renderSnippet(t Theme, raw string, maxWidth int) string {
	clean := singleLine(raw)
	if clean == "" || maxWidth <= 0 {
		return ""
	}
	// Truncate plain text with markers accounted for approximately, then style markers.
	plainLimit := maxWidth + strings.Count(clean, "«") + strings.Count(clean, "»")
	if lipgloss.Width(clean) > plainLimit {
		clean = truncateWidth(clean, plainLimit)
	}

	var b strings.Builder
	remaining := clean
	writtenWidth := 0
	for remaining != "" && writtenWidth < maxWidth {
		openIdx := strings.Index(remaining, "«")
		if openIdx < 0 {
			part := truncateWidth(remaining, maxWidth-writtenWidth)
			b.WriteString(t.SnippetText.Render(part))
			break
		}
		if openIdx > 0 {
			before := truncateWidth(remaining[:openIdx], maxWidth-writtenWidth)
			b.WriteString(t.SnippetText.Render(before))
			writtenWidth += lipgloss.Width(before)
			if writtenWidth >= maxWidth {
				break
			}
		}
		afterOpen := remaining[openIdx+len("«"):]
		closeIdx := strings.Index(afterOpen, "»")
		if closeIdx < 0 {
			part := truncateWidth(afterOpen, maxWidth-writtenWidth)
			b.WriteString(t.SnippetMatch.Render(part))
			break
		}
		matched := truncateWidth(afterOpen[:closeIdx], maxWidth-writtenWidth)
		b.WriteString(t.SnippetMatch.Render(matched))
		writtenWidth += lipgloss.Width(matched)
		remaining = afterOpen[closeIdx+len("»"):]
	}
	return b.String()
}

// renderMarkdownBody formats markdown text cleanly for terminal reading:
// headings, fenced code blocks, blockquotes, and lists, wrapped safely to width.
func renderMarkdownBody(t Theme, raw string, width int) string {
	clean := sanitizeUntrusted(raw)
	if strings.TrimSpace(clean) == "" {
		return ""
	}
	if width < 12 {
		width = 12
	}

	lines := strings.Split(clean, "\n")
	out := make([]string, 0, len(lines))
	inCode := false

	for _, line := range lines {
		trimmed := strings.TrimSpace(line)
		if strings.HasPrefix(trimmed, "```") {
			inCode = !inCode
			lang := strings.TrimSpace(strings.TrimPrefix(trimmed, "```"))
			if inCode && lang != "" {
				out = append(out, t.MetaText.Render("┌─ "+lang))
			} else if inCode {
				out = append(out, t.MetaText.Render("┌─ code"))
			} else {
				out = append(out, t.MetaText.Render("└─"))
			}
			continue
		}

		if inCode {
			wrapped := wrapPlainText(line, max(width-2, 8))
			for _, wl := range wrapped {
				out = append(out, t.MetaText.Render("│ ")+t.BodyCode.Render(wl))
			}
			continue
		}

		if trimmed == "" {
			out = append(out, "")
			continue
		}

		// Headings
		if strings.HasPrefix(trimmed, "#") {
			hashes := 0
			for hashes < len(trimmed) && trimmed[hashes] == '#' {
				hashes++
			}
			if hashes > 0 && hashes <= 6 && (hashes == len(trimmed) || trimmed[hashes] == ' ') {
				headingText := strings.TrimSpace(trimmed[hashes:])
				prefix := "▸ "
				if hashes == 1 {
					prefix = "◈ "
				}
				wrapped := wrapPlainText(headingText, max(width-2, 8))
				for i, wl := range wrapped {
					if i == 0 {
						out = append(out, t.BodyHeading.Render(prefix+wl))
					} else {
						out = append(out, t.BodyHeading.Render("  "+wl))
					}
				}
				continue
			}
		}

		// Blockquotes
		if strings.HasPrefix(trimmed, ">") {
			quote := strings.TrimSpace(strings.TrimPrefix(trimmed, ">"))
			wrapped := wrapPlainText(quote, max(width-2, 8))
			for _, wl := range wrapped {
				out = append(out, t.Hairline.Render("▎ ")+t.BodyQuote.Render(wl))
			}
			continue
		}

		// Bullet items
		if strings.HasPrefix(trimmed, "- ") || strings.HasPrefix(trimmed, "* ") {
			item := strings.TrimSpace(trimmed[2:])
			wrapped := wrapPlainText(item, max(width-2, 8))
			for i, wl := range wrapped {
				if i == 0 {
					out = append(out, t.RowCursor.Render("• ")+t.BodyText.Render(wl))
				} else {
					out = append(out, "  "+t.BodyText.Render(wl))
				}
			}
			continue
		}

		wrapped := wrapPlainText(line, width)
		for _, wl := range wrapped {
			out = append(out, t.BodyText.Render(wl))
		}
	}

	return strings.Join(out, "\n")
}

// wrapPlainText wraps a single plain line (without newlines) to maxWidth cells.
func wrapPlainText(line string, maxWidth int) []string {
	if maxWidth <= 0 {
		return []string{line}
	}
	if line == "" || lipgloss.Width(line) <= maxWidth {
		return []string{line}
	}
	wrapped := lipgloss.Wrap(line, maxWidth, " -/.,:;")
	return strings.Split(wrapped, "\n")
}

// formatShortTimestamp formats an ISO-8601 timestamp into a compact readable form.
func formatShortTimestamp(ts string) string {
	if ts == "" {
		return "—"
	}
	parsed, ok := parseTimestamp(ts)
	if !ok {
		return truncateWidth(ts, 16)
	}
	return parsed.Format("Jan 02 15:04")
}

// formatTimeOnly formats an ISO-8601 timestamp as HH:MM:SS for timeline messages.
func formatTimeOnly(ts string) string {
	if ts == "" {
		return ""
	}
	parsed, ok := parseTimestamp(ts)
	if !ok {
		return truncateWidth(ts, 12)
	}
	return parsed.Format("15:04:05")
}

// formatFullTimestamp formats an ISO-8601 timestamp for metadata cards.
func formatFullTimestamp(ts string) string {
	if ts == "" {
		return "—"
	}
	parsed, ok := parseTimestamp(ts)
	if !ok {
		return ts
	}
	return parsed.UTC().Format("2006-01-02 15:04:05 UTC")
}

func parseTimestamp(ts string) (time.Time, bool) {
	layouts := []string{
		time.RFC3339Nano,
		time.RFC3339,
		"2006-01-02 15:04:05",
		"2006-01-02",
	}
	for _, layout := range layouts {
		if parsed, err := time.Parse(layout, ts); err == nil {
			return parsed, true
		}
	}
	return time.Time{}, false
}

// formatDurationMs formats millisecond durations concisely.
func formatDurationMs(ms int64) string {
	if ms < 0 {
		return "0ms"
	}
	if ms < 1000 {
		return fmt.Sprintf("%dms", ms)
	}
	sec := float64(ms) / 1000.0
	if sec < 60 {
		return fmt.Sprintf("%.1fs", sec)
	}
	mins := int(sec) / 60
	rem := int(sec) % 60
	return fmt.Sprintf("%dm%02ds", mins, rem)
}

// formatBytes renders file sizes cleanly.
func formatBytes(n int64) string {
	if n < 0 {
		return "0 B"
	}
	switch {
	case n < 1024:
		return fmt.Sprintf("%d B", n)
	case n < 1024*1024:
		return fmt.Sprintf("%.1f KiB", float64(n)/1024.0)
	case n < 1024*1024*1024:
		return fmt.Sprintf("%.2f MiB", float64(n)/(1024.0*1024.0))
	default:
		return fmt.Sprintf("%.2f GiB", float64(n)/(1024.0*1024.0*1024.0))
	}
}

// formatCount renders token or message counts cleanly.
func formatCount(n int64) string {
	switch {
	case n >= 1_000_000:
		return fmt.Sprintf("%.1fM", float64(n)/1_000_000.0)
	case n >= 1_000:
		return fmt.Sprintf("%.1fk", float64(n)/1_000.0)
	default:
		return fmt.Sprintf("%d", n)
	}
}

// shortMemoryTitle returns a concise display label for a memory record.
func shortMemoryTitle(path, summary, id string) string {
	if base := filepath.Base(strings.TrimSpace(path)); base != "" && base != "." && base != string(filepath.Separator) {
		return base
	}
	if s := singleLine(summary); s != "" {
		return s
	}
	return id
}

// shortHash returns a concise prefix of a content hash while preserving full value elsewhere.
func shortHash(h string) string {
	if len(h) <= 16 {
		return h
	}
	return h[:16] + "…"
}

// formatRelativeMs formats an epoch-millisecond timestamp as a human age.
func formatRelativeMs(epochMs int64, now time.Time) string {
	if epochMs <= 0 {
		return "never"
	}
	ts := time.UnixMilli(epochMs).UTC()
	age := now.Sub(ts)
	if age < 0 {
		age = 0
	}
	switch {
	case age < time.Minute:
		return fmt.Sprintf("%ds ago", int(age.Seconds()))
	case age < time.Hour:
		return fmt.Sprintf("%dm ago", int(age.Minutes()))
	case age < 24*time.Hour:
		return fmt.Sprintf("%dh ago", int(age.Hours()))
	default:
		return ts.Format("2006-01-02 15:04 UTC")
	}
}
