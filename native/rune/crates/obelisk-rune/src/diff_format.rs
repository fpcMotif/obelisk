// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use rune::{El, col, row, text};
use rune_kit::Kit;
use rune_kit::diff::{FileDiff, LineKind, parse};
use serde_json::Value;

use crate::theme::obelisk_tokens;

/// Attempts to extract one or more structured [`FileDiff`] items from a tool call's
/// `file_path`, `input_json`, and optional `result_content`.
pub fn extract_tool_diffs(
    file_path: Option<&str>,
    input_json: Option<&str>,
    result_content: Option<&str>,
) -> Vec<FileDiff> {
    if let Some(raw_input) = input_json.map(str::trim).filter(|s| !s.is_empty()) {
        if let Ok(val) = serde_json::from_str::<Value>(raw_input) {
            let diffs = extract_diffs_from_json(&val, file_path);
            if !diffs.is_empty() {
                return diffs;
            }
        }
        let diffs = extract_diffs_from_patch_str(raw_input);
        if !diffs.is_empty() {
            return diffs;
        }
    }

    if let Some(raw_res) = result_content.map(str::trim).filter(|s| !s.is_empty()) {
        let diffs = extract_diffs_from_patch_str(raw_res);
        if !diffs.is_empty() {
            return diffs;
        }
    }

    Vec::new()
}

fn extract_diffs_from_json(val: &Value, fallback_path: Option<&str>) -> Vec<FileDiff> {
    let Some(obj) = val.as_object() else {
        if let Some(s) = val.as_str() {
            return extract_diffs_from_patch_str(s);
        }
        return Vec::new();
    };

    let path = obj
        .get("file_path")
        .or_else(|| obj.get("path"))
        .or_else(|| obj.get("target_file"))
        .and_then(Value::as_str)
        .or(fallback_path)
        .unwrap_or("file");

    // 1. Direct `old_string` + `new_string` (or `oldText` + `newText`)
    if let (Some(old_s), Some(new_s)) = (
        obj.get("old_string")
            .or_else(|| obj.get("old_str"))
            .or_else(|| obj.get("oldText"))
            .and_then(Value::as_str),
        obj.get("new_string")
            .or_else(|| obj.get("new_str"))
            .or_else(|| obj.get("newText"))
            .and_then(Value::as_str),
    ) {
        return vec![FileDiff::from_texts(path, old_s, new_s)];
    }

    // 2. Multi-hunk `edits` array of `{ old_string, new_string }`
    if let Some(edits) = obj.get("edits").and_then(Value::as_array) {
        let mut out = Vec::new();
        for (idx, edit) in edits.iter().enumerate() {
            if let (Some(old_s), Some(new_s)) = (
                edit.get("old_string")
                    .or_else(|| edit.get("oldText"))
                    .and_then(Value::as_str),
                edit.get("new_string")
                    .or_else(|| edit.get("newText"))
                    .and_then(Value::as_str),
            ) {
                let label = if edits.len() > 1 {
                    format!("{path} (#{})", idx + 1)
                } else {
                    path.to_owned()
                };
                out.push(FileDiff::from_texts(label, old_s, new_s));
            }
        }
        if !out.is_empty() {
            return out;
        }
    }

    // 3. Patch string inside JSON properties (`input`, `patch`, `diff`, `changes`)
    for key in ["input", "patch", "diff", "content"] {
        if let Some(patch_str) = obj.get(key).and_then(Value::as_str) {
            let diffs = extract_diffs_from_patch_str(patch_str);
            if !diffs.is_empty() {
                return diffs;
            }
        }
    }

    Vec::new()
}

pub fn extract_diffs_from_patch_str(raw: &str) -> Vec<FileDiff> {
    let trimmed = raw.trim();
    if (trimmed.contains("*** Begin Patch")
        || trimmed.contains("*** Update File:")
        || trimmed.contains("*** Add File:")
        || trimmed.contains("*** Delete File:"))
        && let Some(unified) = convert_apply_patch_to_unified(trimmed)
    {
        let parsed = parse(&unified);
        if !parsed.is_empty() {
            return parsed;
        }
    }

    if (trimmed.contains("diff --git ") || (trimmed.contains("--- ") && trimmed.contains("+++ ")))
        && trimmed.contains("@@")
    {
        let parsed = parse(trimmed);
        if !parsed.is_empty() {
            return parsed;
        }
    }

    if trimmed.starts_with("@@ -") && trimmed.contains(" @@") {
        let synthetic = format!("--- a/file\n+++ b/file\n{trimmed}\n");
        let parsed = parse(&synthetic);
        if !parsed.is_empty() {
            return parsed;
        }
    }

    Vec::new()
}

/// Converts `*** Begin Patch` / `*** Update File:` style patches into standard unified git diffs
/// so [`rune_kit::diff::parse`] produces exact [`FileDiff`] hunks and +/- statistics.
pub fn convert_apply_patch_to_unified(patch: &str) -> Option<String> {
    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Op {
        Update,
        Add,
        Delete,
    }

    let mut out = String::new();
    let mut current_file: Option<(Op, String)> = None;
    let mut current_hunk_section = String::new();
    let mut current_hunk_lines: Vec<String> = Vec::new();
    let mut in_hunk = false;
    let mut old_cursor: u32 = 1;
    let mut new_cursor: u32 = 1;

    let flush_hunk = |out: &mut String,
                      in_hunk: &mut bool,
                      section: &mut String,
                      lines: &mut Vec<String>,
                      old_cursor: &mut u32,
                      new_cursor: &mut u32| {
        if !*in_hunk || lines.is_empty() {
            lines.clear();
            section.clear();
            *in_hunk = false;
            return;
        }
        let mut old_count: u32 = 0;
        let mut new_count: u32 = 0;
        for l in lines.iter() {
            if l.starts_with('-') {
                old_count += 1;
            } else if l.starts_with('+') {
                new_count += 1;
            } else {
                old_count += 1;
                new_count += 1;
            }
        }
        let old_start = if old_count == 0 { 0 } else { *old_cursor };
        let new_start = if new_count == 0 { 0 } else { *new_cursor };
        if section.is_empty() {
            out.push_str(&format!(
                "@@ -{old_start},{old_count} +{new_start},{new_count} @@\n"
            ));
        } else {
            out.push_str(&format!(
                "@@ -{old_start},{old_count} +{new_start},{new_count} @@ {}\n",
                section.trim()
            ));
        }
        for l in lines.drain(..) {
            out.push_str(&l);
            out.push('\n');
        }
        *old_cursor = old_cursor.saturating_add(old_count);
        *new_cursor = new_cursor.saturating_add(new_count);
        section.clear();
        *in_hunk = false;
    };

    let emit_file_header = |out: &mut String, op: Op, path: &str| match op {
        Op::Update => {
            out.push_str(&format!("--- a/{path}\n+++ b/{path}\n"));
        }
        Op::Add => {
            out.push_str(&format!("--- /dev/null\n+++ b/{path}\n"));
        }
        Op::Delete => {
            out.push_str(&format!("--- a/{path}\n+++ /dev/null\n"));
        }
    };

    for raw_line in patch.lines() {
        let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
        if line.starts_with("*** Begin Patch") || line.starts_with("*** End of File") {
            continue;
        }
        if line.starts_with("*** End Patch") {
            flush_hunk(
                &mut out,
                &mut in_hunk,
                &mut current_hunk_section,
                &mut current_hunk_lines,
                &mut old_cursor,
                &mut new_cursor,
            );
            current_file = None;
            continue;
        }
        if let Some(rest) = line.strip_prefix("*** Update File:") {
            flush_hunk(
                &mut out,
                &mut in_hunk,
                &mut current_hunk_section,
                &mut current_hunk_lines,
                &mut old_cursor,
                &mut new_cursor,
            );
            let p = rest.trim().to_owned();
            emit_file_header(&mut out, Op::Update, &p);
            current_file = Some((Op::Update, p));
            old_cursor = 1;
            new_cursor = 1;
            continue;
        }
        if let Some(rest) = line.strip_prefix("*** Add File:") {
            flush_hunk(
                &mut out,
                &mut in_hunk,
                &mut current_hunk_section,
                &mut current_hunk_lines,
                &mut old_cursor,
                &mut new_cursor,
            );
            let p = rest.trim().to_owned();
            emit_file_header(&mut out, Op::Add, &p);
            current_file = Some((Op::Add, p));
            old_cursor = 1;
            new_cursor = 1;
            in_hunk = true;
            continue;
        }
        if let Some(rest) = line.strip_prefix("*** Delete File:") {
            flush_hunk(
                &mut out,
                &mut in_hunk,
                &mut current_hunk_section,
                &mut current_hunk_lines,
                &mut old_cursor,
                &mut new_cursor,
            );
            let p = rest.trim().to_owned();
            emit_file_header(&mut out, Op::Delete, &p);
            current_file = Some((Op::Delete, p));
            old_cursor = 1;
            new_cursor = 1;
            in_hunk = true;
            continue;
        }
        if line.starts_with("*** Move to:") {
            continue;
        }

        if let Some((op, _)) = &current_file {
            if let Some(after_at) = line.strip_prefix("@@") {
                flush_hunk(
                    &mut out,
                    &mut in_hunk,
                    &mut current_hunk_section,
                    &mut current_hunk_lines,
                    &mut old_cursor,
                    &mut new_cursor,
                );
                let sec = after_at.trim().trim_end_matches("@@").trim();
                current_hunk_section = sec.to_owned();
                in_hunk = true;
                continue;
            }

            if !in_hunk {
                in_hunk = true;
            }
            if line.starts_with('+') || line.starts_with('-') || line.starts_with(' ') {
                current_hunk_lines.push(line.to_owned());
            } else if *op == Op::Add {
                current_hunk_lines.push(format!("+{line}"));
            } else if *op == Op::Delete {
                current_hunk_lines.push(format!("-{line}"));
            } else {
                current_hunk_lines.push(format!(" {line}"));
            }
        }
    }

    flush_hunk(
        &mut out,
        &mut in_hunk,
        &mut current_hunk_section,
        &mut current_hunk_lines,
        &mut old_cursor,
        &mut new_cursor,
    );

    if out.trim().is_empty() {
        None
    } else {
        Some(out)
    }
}

/// Renders structured [`FileDiff`] entries as clean unified diff cards with `+additions / −deletions`
/// headers, hunk markers, line numbers, and green/red added/removed monospace lines.
pub fn render_file_diffs(files: &[FileDiff], k: &Kit) -> El {
    let tok = obelisk_tokens(k.dark);
    let mut out = col().w_full().gap(8.0);

    for file in files {
        let title = file
            .new_path
            .as_deref()
            .or(file.old_path.as_deref())
            .unwrap_or("diff");
        let adds = file.additions();
        let dels = file.deletions();

        let mut card = col()
            .w_full()
            .radius(k.radius.sm)
            .border(1.0, k.c.border_muted)
            .clip_rounded(k.radius.sm)
            .fill(tok.code_bg)
            .child(
                row()
                    .w_full()
                    .px(10.0)
                    .py(6.0)
                    .gap(8.0)
                    .center_y()
                    .justify_between()
                    .fill(k.c.layer_02)
                    .child(
                        text(title.to_owned())
                            .font(k.ty.mono)
                            .color(k.c.text_strong)
                            .shrink()
                            .min_w(0.0)
                            .truncate_middle(),
                    )
                    .child(
                        row()
                            .gap(6.0)
                            .center_y()
                            .child(
                                text(format!("+{adds}"))
                                    .font(k.ty.mono)
                                    .color(tok.diff_add_fg),
                            )
                            .child(
                                text(format!("−{dels}"))
                                    .font(k.ty.mono)
                                    .color(tok.diff_del_fg),
                            ),
                    ),
            );

        for hunk in &file.hunks {
            card = card.child(
                row().w_full().px(10.0).py(3.0).fill(k.c.layer_01).child(
                    text(hunk.header())
                        .font(k.ty.mono)
                        .color(k.c.text_faint)
                        .shrink()
                        .min_w(0.0)
                        .truncate(),
                ),
            );

            for line in &hunk.lines {
                let (prefix, bg, fg, line_no) = match line.kind {
                    LineKind::Added => (
                        "+",
                        tok.diff_add_bg,
                        tok.diff_add_fg,
                        line.new.map(|n| n.to_string()).unwrap_or_default(),
                    ),
                    LineKind::Removed => (
                        "-",
                        tok.diff_del_bg,
                        tok.diff_del_fg,
                        line.old.map(|n| n.to_string()).unwrap_or_default(),
                    ),
                    LineKind::Context => (
                        " ",
                        tok.code_bg,
                        k.c.text_muted,
                        line.new
                            .or(line.old)
                            .map(|n| n.to_string())
                            .unwrap_or_default(),
                    ),
                };

                let clean_line = line.text.trim_end_matches(['\n', '\r']);
                let display_line = format!("{prefix}{clean_line}");
                card = card.child(
                    row()
                        .w_full()
                        .px(10.0)
                        .py(1.5)
                        .gap(8.0)
                        .fill(bg)
                        .child(
                            text(format!("{line_no:>4}"))
                                .font(k.ty.mono)
                                .color(k.c.text_faint),
                        )
                        .child(
                            text(display_line)
                                .font(k.ty.mono)
                                .color(fg)
                                .selectable(true)
                                .shrink()
                                .min_w(0.0)
                                .wrap_anywhere(),
                        ),
                );
            }
        }

        out = out.child(card);
    }

    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extracts_old_and_new_string_edit_diff() {
        let input = r#"{"file_path":"/Users/dev/obelisk/src/db.ts","old_string":"a = 1;\n","new_string":"a = 2;\n"}"#;
        let diffs = extract_tool_diffs(Some("/Users/dev/obelisk/src/db.ts"), Some(input), None);
        assert_eq!(diffs.len(), 1);
        assert_eq!(diffs[0].additions(), 1);
        assert_eq!(diffs[0].deletions(), 1);
    }

    #[test]
    fn converts_apply_patch_format_into_file_diff() {
        let input = "{\"input\":\"*** Begin Patch\\n*** Update File: native/rune/Cargo.toml\\n@@\\n [dependencies]\\n-rusqlite = \\\"0.44\\\"\\n+rusqlite = { version = \\\"0.44\\\", features = [\\\"bundled\\\", \\\"functions\\\"] }\\n*** End Patch\\n\"}";
        let diffs = extract_tool_diffs(Some("native/rune/Cargo.toml"), Some(input), None);
        assert_eq!(diffs.len(), 1);
        assert_eq!(diffs[0].new_path.as_deref(), Some("native/rune/Cargo.toml"));
        assert_eq!(diffs[0].additions(), 1);
        assert_eq!(diffs[0].deletions(), 1);
    }
}
