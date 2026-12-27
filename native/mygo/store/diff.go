// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

package store

import (
	"bytes"
	"encoding/json"
	"slices"
	"strconv"
	"strings"
	"unicode/utf8"
)

const (
	// MaxFormattedPayloadBytes bounds formatted input/output strings so untrusted
	// megabyte tool payloads cannot blow up memory in GUI or TUI views.
	MaxFormattedPayloadBytes = 256 * 1024

	// MaxDiffInputLines caps per-side line counts fed to the DP LCS diff solver.
	MaxDiffInputLines = 2000

	// maxDiffMatrixCells caps DP memory (~16 MiB worst case) before falling back
	// to a simple removed+added block.
	maxDiffMatrixCells = 4_000_000

	argPreviewMaxRunes = 90
)

var argPreviewKeyOrder = []string{
	"file_path",
	"command",
	"path",
	"query",
	"description",
	"pattern",
	"url",
	"name",
	"title",
}

// FormatToolCall produces a provider-agnostic, memory-bounded ToolPresentation
// for GUI and TUI renderers. All transcript fields are treated as untrusted data.
func FormatToolCall(tc AssembledToolCall) ToolPresentation {
	pres := ToolPresentation{
		Kind:       ToolKindDefault,
		ToolName:   tc.Name,
		ArgPreview: ExtractArgPreview(tc.InputJSON, tc.FilePath),
		FilePath:   tc.FilePath,
	}

	if tc.Result != nil {
		pres.IsError = tc.Result.IsError || isFailureExitCode(tc.Result.Content)
		out, isJSON, trunc := formatBoundedPayload(tc.Result.Content, MaxFormattedPayloadBytes)
		pres.FormattedOutput = out
		pres.OutputIsJSON = isJSON
		if trunc {
			pres.Truncated = true
		}
	}

	inFormatted, inIsJSON, inTrunc := formatBoundedPayload(tc.InputJSON, MaxFormattedPayloadBytes)
	pres.FormattedInput = inFormatted
	pres.InputIsJSON = inIsJSON
	if inTrunc {
		pres.Truncated = true
	}

	var parsed any
	var obj map[string]any
	if trimmed := strings.TrimSpace(tc.InputJSON); trimmed != "" {
		if err := json.Unmarshal([]byte(trimmed), &parsed); err == nil {
			if m, ok := parsed.(map[string]any); ok {
				obj = m
			}
		}
	}

	if obj != nil {
		if pres.FilePath == "" {
			if fp := stringField(obj, "file_path"); fp != "" {
				pres.FilePath = fp
			} else if p := stringField(obj, "path"); p != "" {
				pres.FilePath = p
			}
		}
		pres.Description = stringField(obj, "description")
	}

	// 1. Canonical skill presentation always wins.
	if tc.Presentation == "skill" {
		pres.Kind = ToolKindSkill
		return pres
	}

	// 2. Structural edit diffs: old_string/new_string, oldText/newText, or unified diff/patch.
	if diffLines, diffTrunc, ok := extractToolDiff(parsed, obj); ok {
		pres.Kind = ToolKindEdit
		pres.Diff = diffLines
		if diffTrunc {
			pres.Truncated = true
		}
		for _, line := range diffLines {
			switch line.Kind {
			case DiffAdded:
				pres.AddedLines++
			case DiffRemoved:
				pres.RemovedLines++
			}
		}
		return pres
	}

	// 3. Shell/command invocation detected structurally via command/cmd field.
	if obj != nil {
		if cmd := stringField(obj, "command"); cmd != "" {
			pres.Kind = ToolKindTerminal
			boundedCmd, cmdTrunc := truncateUTF8(cmd, MaxFormattedPayloadBytes)
			pres.Command = boundedCmd
			if cmdTrunc {
				pres.Truncated = true
			}
			return pres
		}
		if cmd := stringField(obj, "cmd"); cmd != "" {
			pres.Kind = ToolKindTerminal
			boundedCmd, cmdTrunc := truncateUTF8(cmd, MaxFormattedPayloadBytes)
			pres.Command = boundedCmd
			if cmdTrunc {
				pres.Truncated = true
			}
			return pres
		}
	}

	return pres
}

// ExtractArgPreview extracts a concise single-line preview from tool input JSON
// following app/src/renderer/src/tool-renderer.js precedence.
func ExtractArgPreview(inputJSON, fallbackFilePath string) string {
	trimmed := strings.TrimSpace(inputJSON)
	if trimmed == "" {
		return truncateRunes(fallbackFilePath, argPreviewMaxRunes)
	}

	var parsed any
	if err := json.Unmarshal([]byte(trimmed), &parsed); err != nil {
		return truncateRunes(inputJSON, argPreviewMaxRunes)
	}

	switch v := parsed.(type) {
	case string:
		return truncateRunes(v, argPreviewMaxRunes)
	case map[string]any:
		for _, key := range argPreviewKeyOrder {
			if s := stringField(v, key); s != "" {
				return s
			}
		}
		keys := make([]string, 0, len(v))
		for k := range v {
			keys = append(keys, k)
		}
		slices.Sort(keys)
		for _, k := range keys {
			if s, ok := v[k].(string); ok && s != "" && utf8.RuneCountInString(s) < argPreviewMaxRunes {
				return s
			}
		}
		compact, err := json.Marshal(v)
		if err == nil {
			preview := truncateRunes(string(compact), argPreviewMaxRunes)
			if preview != "{}" {
				return preview
			}
		}
	default:
		compact, err := json.Marshal(v)
		if err == nil {
			return truncateRunes(string(compact), argPreviewMaxRunes)
		}
	}

	if fallbackFilePath != "" {
		return truncateRunes(fallbackFilePath, argPreviewMaxRunes)
	}
	return truncateRunes(trimmed, argPreviewMaxRunes)
}

// ComputeLineDiff computes a crisp line-level diff between oldText and newText
// in pure Go with 1-based OldLine/NewLine numbers and bounded memory.
func ComputeLineDiff(oldText, newText string) []DiffLine {
	lines, _ := computeLineDiffBounded(oldText, newText)
	return lines
}

// ParseUnifiedDiff parses unified diff or patch text into DiffLine entries.
func ParseUnifiedDiff(patch string) []DiffLine {
	lines, _ := parseUnifiedDiffBounded(patch)
	return lines
}

func extractToolDiff(parsed any, obj map[string]any) ([]DiffLine, bool, bool) {
	if obj != nil {
		if oldStr, newStr, ok := stringPair(obj, "old_string", "new_string"); ok {
			lines, trunc := computeLineDiffBounded(oldStr, newStr)
			return lines, trunc, true
		}
		if oldStr, newStr, ok := stringPair(obj, "oldText", "newText"); ok {
			lines, trunc := computeLineDiffBounded(oldStr, newStr)
			return lines, trunc, true
		}
		for _, key := range []string{"diff", "patch", "unified_diff"} {
			if patch := stringField(obj, key); patch != "" {
				lines, trunc := parseUnifiedDiffBounded(patch)
				if len(lines) > 0 {
					return lines, trunc, true
				}
			}
		}
	}
	if s, ok := parsed.(string); ok && looksLikeUnifiedPatch(s) {
		lines, trunc := parseUnifiedDiffBounded(s)
		if len(lines) > 0 {
			return lines, trunc, true
		}
	}
	return nil, false, false
}

func looksLikeUnifiedPatch(s string) bool {
	return strings.HasPrefix(s, "*** Begin Patch") ||
		strings.Contains(s, "\n@@ ") ||
		strings.HasPrefix(s, "@@ ") ||
		(strings.Contains(s, "--- ") && strings.Contains(s, "+++ "))
}

func stringPair(obj map[string]any, oldKey, newKey string) (string, string, bool) {
	rawOld, hasOld := obj[oldKey]
	rawNew, hasNew := obj[newKey]
	if !hasOld && !hasNew {
		return "", "", false
	}
	var oldStr, newStr string
	if hasOld && rawOld != nil {
		s, ok := rawOld.(string)
		if !ok {
			return "", "", false
		}
		oldStr = s
	}
	if hasNew && rawNew != nil {
		s, ok := rawNew.(string)
		if !ok {
			return "", "", false
		}
		newStr = s
	}
	return oldStr, newStr, true
}

func stringField(obj map[string]any, key string) string {
	v, ok := obj[key]
	if !ok || v == nil {
		return ""
	}
	s, ok := v.(string)
	if !ok {
		return ""
	}
	return s
}

func computeLineDiffBounded(oldText, newText string) ([]DiffLine, bool) {
	oldLines := splitDiffLines(oldText)
	newLines := splitDiffLines(newText)

	truncated := false
	if len(oldLines) > MaxDiffInputLines {
		oldLines = oldLines[:MaxDiffInputLines]
		truncated = true
	}
	if len(newLines) > MaxDiffInputLines {
		newLines = newLines[:MaxDiffInputLines]
		truncated = true
	}

	// Trim shared prefix and suffix to shrink the DP window.
	prefix := 0
	for prefix < len(oldLines) && prefix < len(newLines) && oldLines[prefix] == newLines[prefix] {
		prefix++
	}
	oldEnd := len(oldLines)
	newEnd := len(newLines)
	for oldEnd > prefix && newEnd > prefix && oldLines[oldEnd-1] == newLines[newEnd-1] {
		oldEnd--
		newEnd--
	}

	result := make([]DiffLine, 0, len(oldLines)+len(newLines))
	for i := 0; i < prefix; i++ {
		result = append(result, DiffLine{
			Kind:    DiffContext,
			OldLine: i + 1,
			NewLine: i + 1,
			Text:    oldLines[i],
		})
	}

	midOld := oldLines[prefix:oldEnd]
	midNew := newLines[prefix:newEnd]
	m := len(midOld)
	n := len(midNew)

	if m == 0 {
		for j := 0; j < n; j++ {
			result = append(result, DiffLine{
				Kind:    DiffAdded,
				NewLine: prefix + j + 1,
				Text:    midNew[j],
			})
		}
	} else if n == 0 {
		for i := 0; i < m; i++ {
			result = append(result, DiffLine{
				Kind:    DiffRemoved,
				OldLine: prefix + i + 1,
				Text:    midOld[i],
			})
		}
	} else if int64(m+1)*int64(n+1) > maxDiffMatrixCells {
		// Guard memory on large dissimilar edits.
		truncated = true
		for i := 0; i < m; i++ {
			result = append(result, DiffLine{
				Kind:    DiffRemoved,
				OldLine: prefix + i + 1,
				Text:    midOld[i],
			})
		}
		for j := 0; j < n; j++ {
			result = append(result, DiffLine{
				Kind:    DiffAdded,
				NewLine: prefix + j + 1,
				Text:    midNew[j],
			})
		}
	} else {
		// Bottom-up LCS table over midOld[0..m] x midNew[0..n].
		cols := n + 1
		dp := make([]int32, (m+1)*cols)
		for i := m - 1; i >= 0; i-- {
			row := i * cols
			nextRow := (i + 1) * cols
			for j := n - 1; j >= 0; j-- {
				if midOld[i] == midNew[j] {
					dp[row+j] = dp[nextRow+j+1] + 1
				} else if dp[nextRow+j] >= dp[row+j+1] {
					dp[row+j] = dp[nextRow+j]
				} else {
					dp[row+j] = dp[row+j+1]
				}
			}
		}

		i, j := 0, 0
		for i < m && j < n {
			if midOld[i] == midNew[j] {
				result = append(result, DiffLine{
					Kind:    DiffContext,
					OldLine: prefix + i + 1,
					NewLine: prefix + j + 1,
					Text:    midOld[i],
				})
				i++
				j++
			} else if dp[(i+1)*cols+j] >= dp[i*cols+j+1] {
				result = append(result, DiffLine{
					Kind:    DiffRemoved,
					OldLine: prefix + i + 1,
					Text:    midOld[i],
				})
				i++
			} else {
				result = append(result, DiffLine{
					Kind:    DiffAdded,
					NewLine: prefix + j + 1,
					Text:    midNew[j],
				})
				j++
			}
		}
		for i < m {
			result = append(result, DiffLine{
				Kind:    DiffRemoved,
				OldLine: prefix + i + 1,
				Text:    midOld[i],
			})
			i++
		}
		for j < n {
			result = append(result, DiffLine{
				Kind:    DiffAdded,
				NewLine: prefix + j + 1,
				Text:    midNew[j],
			})
			j++
		}
	}

	for offset := 0; offset < len(oldLines)-oldEnd; offset++ {
		result = append(result, DiffLine{
			Kind:    DiffContext,
			OldLine: oldEnd + offset + 1,
			NewLine: newEnd + offset + 1,
			Text:    oldLines[oldEnd+offset],
		})
	}

	return result, truncated
}

func parseUnifiedDiffBounded(patch string) ([]DiffLine, bool) {
	rawLines := splitDiffLines(patch)
	truncated := false
	if len(rawLines) > MaxDiffInputLines*2 {
		rawLines = rawLines[:MaxDiffInputLines*2]
		truncated = true
	}

	result := make([]DiffLine, 0, len(rawLines))
	oldLine, newLine := 0, 0
	inHunk := false

	for _, line := range rawLines {
		if strings.HasPrefix(line, "@@") {
			if ol, nl, ok := parseHunkHeader(line); ok {
				oldLine, newLine = ol, nl
				inHunk = true
				continue
			}
		}
		if strings.HasPrefix(line, "diff --git ") ||
			strings.HasPrefix(line, "index ") ||
			strings.HasPrefix(line, "--- ") ||
			strings.HasPrefix(line, "+++ ") ||
			strings.HasPrefix(line, "*** Begin Patch") ||
			strings.HasPrefix(line, "*** End Patch") ||
			strings.HasPrefix(line, "*** Update File:") ||
			strings.HasPrefix(line, "*** Add File:") ||
			strings.HasPrefix(line, "*** Delete File:") ||
			strings.HasPrefix(line, `\ No newline at end of file`) {
			continue
		}
		if strings.HasPrefix(line, "+") {
			dl := DiffLine{Kind: DiffAdded, Text: line[1:]}
			if inHunk {
				dl.NewLine = newLine
				newLine++
			}
			result = append(result, dl)
		} else if strings.HasPrefix(line, "-") {
			dl := DiffLine{Kind: DiffRemoved, Text: line[1:]}
			if inHunk {
				dl.OldLine = oldLine
				oldLine++
			}
			result = append(result, dl)
		} else if strings.HasPrefix(line, " ") {
			dl := DiffLine{Kind: DiffContext, Text: line[1:]}
			if inHunk {
				dl.OldLine = oldLine
				dl.NewLine = newLine
				oldLine++
				newLine++
			}
			result = append(result, dl)
		} else if inHunk {
			dl := DiffLine{Kind: DiffContext, OldLine: oldLine, NewLine: newLine, Text: line}
			oldLine++
			newLine++
			result = append(result, dl)
		}
	}
	return result, truncated
}

func parseHunkHeader(line string) (oldStart, newStart int, ok bool) {
	// Parse "@@ -oldStart[,count] +newStart[,count] @@..."
	rest, found := strings.CutPrefix(line, "@@")
	if !found {
		return 0, 0, false
	}
	endIdx := strings.Index(rest, "@@")
	if endIdx < 0 {
		return 0, 0, false
	}
	fields := strings.Fields(rest[:endIdx])
	if len(fields) < 2 {
		return 0, 0, false
	}
	oldPart, ok1 := strings.CutPrefix(fields[0], "-")
	newPart, ok2 := strings.CutPrefix(fields[1], "+")
	if !ok1 || !ok2 {
		return 0, 0, false
	}
	oldNumStr, _, _ := strings.Cut(oldPart, ",")
	newNumStr, _, _ := strings.Cut(newPart, ",")
	o, err1 := strconv.Atoi(oldNumStr)
	n, err2 := strconv.Atoi(newNumStr)
	if err1 != nil || err2 != nil {
		return 0, 0, false
	}
	return o, n, true
}

func splitDiffLines(text string) []string {
	if text == "" {
		return nil
	}
	normalized := strings.ReplaceAll(text, "\r\n", "\n")
	lines := strings.Split(normalized, "\n")
	// Drop a single trailing empty element produced by a final newline.
	if len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	return lines
}

func formatBoundedPayload(raw string, maxBytes int) (formatted string, isJSON bool, truncated bool) {
	if raw == "" {
		return "", false, false
	}
	if len(raw) > maxBytes {
		bounded, _ := truncateUTF8(raw, maxBytes)
		return bounded, false, true
	}
	trimmed := strings.TrimSpace(raw)
	if trimmed != "" && (trimmed[0] == '{' || trimmed[0] == '[') && json.Valid([]byte(trimmed)) {
		var buf bytes.Buffer
		if err := json.Indent(&buf, []byte(trimmed), "", "  "); err == nil {
			out := buf.String()
			if len(out) > maxBytes {
				bounded, _ := truncateUTF8(out, maxBytes)
				return bounded, true, true
			}
			return out, true, false
		}
	}
	return raw, false, false
}

func truncateUTF8(s string, maxBytes int) (string, bool) {
	if len(s) <= maxBytes {
		return s, false
	}
	if maxBytes <= 0 {
		return "", true
	}
	cut := maxBytes
	for cut > 0 && !utf8.RuneStart(s[cut]) {
		cut--
	}
	return s[:cut], true
}

func truncateRunes(s string, maxRunes int) string {
	if maxRunes <= 0 || s == "" {
		return ""
	}
	count := 0
	for i := range s {
		if count == maxRunes {
			return s[:i]
		}
		count++
	}
	return s
}

func isFailureExitCode(content string) bool {
	if !strings.HasPrefix(content, "Exit code ") {
		return false
	}
	rest := strings.TrimPrefix(content, "Exit code ")
	firstLine, _, _ := strings.Cut(rest, "\n")
	code, err := strconv.Atoi(strings.TrimSpace(firstLine))
	if err != nil {
		return true
	}
	return code != 0
}
