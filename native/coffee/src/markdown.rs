// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use coffee::{Font, Node, col, rgb, rich, row, span, text, text_size, text_width};

use crate::theme::{
    ACCENT, ACCENT_DEEP, BG_CODE, BORDER_HAIRLINE, FG_MUTED, FG_PRIMARY, FG_SUBTLE,
};
use crate::ui::{label, mono_label};

#[derive(Debug, PartialEq, Eq)]
pub enum MarkdownBlock {
    Heading { level: u8, text: String },
    Paragraph(String),
    ListItem { marker: String, text: String },
    Quote(String),
    Code { lang: Option<String>, code: String },
    Rule,
}

#[derive(Debug, PartialEq, Eq)]
pub enum InlineSegment<'a> {
    Text(&'a str),
    Code(&'a str),
}

pub fn parse_markdown_blocks(input: &str) -> Vec<MarkdownBlock> {
    let mut blocks = Vec::new();
    let mut paragraph_buf = Vec::new();
    let mut in_code = false;
    let mut code_lang: Option<String> = None;
    let mut code_lines = Vec::new();

    let flush_paragraph = |buf: &mut Vec<String>, out: &mut Vec<MarkdownBlock>| {
        if !buf.is_empty() {
            out.push(MarkdownBlock::Paragraph(buf.join("\n")));
            buf.clear();
        }
    };

    for line in input.lines() {
        let trimmed_start = line.trim_start();
        if let Some(fence_rest) = trimmed_start.strip_prefix("```") {
            if in_code {
                blocks.push(MarkdownBlock::Code {
                    lang: code_lang.take(),
                    code: code_lines.join("\n"),
                });
                code_lines.clear();
                in_code = false;
            } else {
                flush_paragraph(&mut paragraph_buf, &mut blocks);
                let lang = fence_rest.trim();
                code_lang = (!lang.is_empty()).then(|| lang.to_owned());
                in_code = true;
            }
            continue;
        }

        if in_code {
            code_lines.push(line.to_owned());
            continue;
        }

        let trimmed = line.trim();
        if trimmed.is_empty() {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            continue;
        }

        if trimmed == "---" || trimmed == "***" || trimmed == "___" {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Rule);
            continue;
        }

        if let Some(h) = trimmed.strip_prefix("#### ") {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Heading {
                level: 4,
                text: h.to_owned(),
            });
            continue;
        }
        if let Some(h) = trimmed.strip_prefix("### ") {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Heading {
                level: 3,
                text: h.to_owned(),
            });
            continue;
        }
        if let Some(h) = trimmed.strip_prefix("## ") {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Heading {
                level: 2,
                text: h.to_owned(),
            });
            continue;
        }
        if let Some(h) = trimmed.strip_prefix("# ") {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Heading {
                level: 1,
                text: h.to_owned(),
            });
            continue;
        }

        if let Some(q) = trimmed.strip_prefix("> ") {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::Quote(q.to_owned()));
            continue;
        }

        if let Some(item) = trimmed
            .strip_prefix("- ")
            .or_else(|| trimmed.strip_prefix("* "))
        {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::ListItem {
                marker: "•".to_owned(),
                text: item.to_owned(),
            });
            continue;
        }

        if let Some((num, rest)) = trimmed.split_once(". ")
            && !num.is_empty()
            && num.bytes().all(|b| b.is_ascii_digit())
        {
            flush_paragraph(&mut paragraph_buf, &mut blocks);
            blocks.push(MarkdownBlock::ListItem {
                marker: format!("{num}."),
                text: rest.to_owned(),
            });
            continue;
        }

        paragraph_buf.push(line.to_owned());
    }

    if in_code {
        blocks.push(MarkdownBlock::Code {
            lang: code_lang,
            code: code_lines.join("\n"),
        });
    }
    flush_paragraph(&mut paragraph_buf, &mut blocks);
    blocks
}

pub fn parse_inline_segments(input: &str) -> Vec<InlineSegment<'_>> {
    let mut segments = Vec::new();
    let mut rest = input;
    while let Some(open) = rest.find('`') {
        let after_open = &rest[open + 1..];
        if let Some(close) = after_open.find('`') {
            if open > 0 {
                segments.push(InlineSegment::Text(&rest[..open]));
            }
            if close > 0 {
                segments.push(InlineSegment::Code(&after_open[..close]));
                rest = &after_open[close + 1..];
            } else {
                segments.push(InlineSegment::Text(&rest[open..open + 2]));
                rest = &after_open[1..];
            }
        } else {
            segments.push(InlineSegment::Text(rest));
            return segments;
        }
    }
    if !rest.is_empty() {
        segments.push(InlineSegment::Text(rest));
    }
    segments
}

pub fn render_inline_text(input: &str, size: f32, fg: u32) -> Node {
    if !input.contains('`') {
        return text(input).size(size).color(rgb(fg));
    }
    let spans = parse_inline_segments(input)
        .into_iter()
        .map(|seg| match seg {
            InlineSegment::Text(t) => span(t).size(size).color(rgb(fg)),
            InlineSegment::Code(c) => span(c)
                .mono()
                .size(size - 0.5)
                .color(rgb(FG_PRIMARY))
                .bg(rgb(BG_CODE))
                .rounded(3),
        });
    rich(spans).size(size).color(rgb(fg))
}

pub fn render_markdown_blocks(input: &str) -> Node {
    let blocks = parse_markdown_blocks(input);
    col()
        .w_full()
        .gap(8)
        .children(blocks.into_iter().map(|block| {
            match block {
                MarkdownBlock::Heading {
                    level,
                    text: heading,
                } => {
                    let sz: f32 = match level {
                        1 => 15.5,
                        2 => 14.0,
                        3 => 13.0,
                        _ => 12.5,
                    };
                    text(heading).pt(4).size(sz).bold().color(rgb(FG_PRIMARY))
                }
                MarkdownBlock::Paragraph(p) => render_inline_text(&p, 12.5, FG_PRIMARY),
                MarkdownBlock::ListItem { marker, text: body } => row()
                    .w_full()
                    .items_start()
                    .gap(8)
                    .pl(4)
                    .child(label(marker, 12.0, ACCENT).shrink(0.0))
                    .child(render_inline_text(&body, 12.5, FG_PRIMARY).grow().min_w(0)),
                MarkdownBlock::Quote(q) => row()
                    .w_full()
                    .pl(10)
                    .py(2)
                    .border_l(2, rgb(ACCENT_DEEP))
                    .child(render_inline_text(&q, 12.0, FG_MUTED).grow().min_w(0)),
                MarkdownBlock::Code { lang, code } => {
                    let mut card = col()
                        .w_full()
                        .rounded(6)
                        .bg(rgb(BG_CODE))
                        .border(1, rgb(BORDER_HAIRLINE));
                    if let Some(l) = lang {
                        card = card.child(
                            row()
                                .w_full()
                                .px(10)
                                .py(4)
                                .border_b(1, rgb(BORDER_HAIRLINE))
                                .child(mono_label(l, 10.5, FG_SUBTLE)),
                        );
                    }
                    card.child(
                        col()
                            .w_full()
                            .p(10)
                            .child(mono_label(code, 11.5, FG_PRIMARY)),
                    )
                }
                MarkdownBlock::Rule => row().w_full().h(1).my(4).bg(rgb(BORDER_HAIRLINE)),
            }
        }))
}

pub fn measure_markdown_blocks(input: &str, max_w: f32) -> f32 {
    let blocks = parse_markdown_blocks(input);
    if blocks.is_empty() {
        return 0.0;
    }
    let gap_total = 8.0 * blocks.len().saturating_sub(1) as f32;
    let content_total: f32 = blocks
        .into_iter()
        .map(|block| match block {
            MarkdownBlock::Heading { level, text } => {
                let sz = match level {
                    1 => 15.5,
                    2 => 14.0,
                    3 => 13.0,
                    _ => 12.5,
                };
                4.0 + text_size(&text, sz, max_w.max(60.0), Font::SYSTEM).h.ceil() + 2.0
            }
            MarkdownBlock::Paragraph(p) => {
                text_size(&p, 12.5, max_w.max(60.0), Font::SYSTEM).h.ceil() + 2.0
            }
            MarkdownBlock::ListItem { marker, text } => {
                let marker_w = text_width(&marker, 12.0, 400, Font::SYSTEM).ceil().max(8.0);
                let body_w = (max_w - 4.0 - marker_w - 8.0).max(60.0);
                text_size(&text, 12.5, body_w, Font::SYSTEM).h.ceil() + 2.0
            }
            MarkdownBlock::Quote(q) => {
                let quote_w = (max_w - 12.0).max(60.0);
                4.0 + text_size(&q, 12.0, quote_w, Font::SYSTEM).h.ceil() + 2.0
            }
            MarkdownBlock::Code { lang, code } => {
                let inner_w = (max_w - 22.0).max(60.0);
                let header_h = match lang {
                    Some(l) => 8.0 + 1.0 + text_size(&l, 10.5, inner_w, Font::MONO).h.ceil(),
                    None => 0.0,
                };
                let body_h = 20.0 + text_size(&code, 11.5, inner_w, Font::MONO).h.ceil();
                2.0 + header_h + body_h + 2.0
            }
            MarkdownBlock::Rule => 9.0,
        })
        .sum();
    content_total + gap_total
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_all_markdown_block_variants() {
        let input = "\
# H1
## H2
### H3
#### H4

First line
Second line

- bullet one
* bullet two
1. first
12. twelfth

> quoted thought

---
***
___

```rust
fn main() {}
```

```
unclosed line";

        let blocks = parse_markdown_blocks(input);
        assert_eq!(
            blocks,
            vec![
                MarkdownBlock::Heading {
                    level: 1,
                    text: "H1".to_owned(),
                },
                MarkdownBlock::Heading {
                    level: 2,
                    text: "H2".to_owned(),
                },
                MarkdownBlock::Heading {
                    level: 3,
                    text: "H3".to_owned(),
                },
                MarkdownBlock::Heading {
                    level: 4,
                    text: "H4".to_owned(),
                },
                MarkdownBlock::Paragraph("First line\nSecond line".to_owned()),
                MarkdownBlock::ListItem {
                    marker: "•".to_owned(),
                    text: "bullet one".to_owned(),
                },
                MarkdownBlock::ListItem {
                    marker: "•".to_owned(),
                    text: "bullet two".to_owned(),
                },
                MarkdownBlock::ListItem {
                    marker: "1.".to_owned(),
                    text: "first".to_owned(),
                },
                MarkdownBlock::ListItem {
                    marker: "12.".to_owned(),
                    text: "twelfth".to_owned(),
                },
                MarkdownBlock::Quote("quoted thought".to_owned()),
                MarkdownBlock::Rule,
                MarkdownBlock::Rule,
                MarkdownBlock::Rule,
                MarkdownBlock::Code {
                    lang: Some("rust".to_owned()),
                    code: "fn main() {}".to_owned(),
                },
                MarkdownBlock::Code {
                    lang: None,
                    code: "unclosed line".to_owned(),
                },
            ]
        );
    }

    #[test]
    fn parses_inline_backtick_segments_and_keeps_unclosed_literal() {
        assert_eq!(parse_inline_segments(""), Vec::<InlineSegment<'_>>::new());
        assert_eq!(
            parse_inline_segments("plain text"),
            vec![InlineSegment::Text("plain text")]
        );
        assert_eq!(
            parse_inline_segments("run `obelisk --build` and `cargo test` now"),
            vec![
                InlineSegment::Text("run "),
                InlineSegment::Code("obelisk --build"),
                InlineSegment::Text(" and "),
                InlineSegment::Code("cargo test"),
                InlineSegment::Text(" now"),
            ]
        );
        assert_eq!(
            parse_inline_segments("`only`"),
            vec![InlineSegment::Code("only")]
        );
        assert_eq!(
            parse_inline_segments("prefix `unclosed"),
            vec![InlineSegment::Text("prefix `unclosed")]
        );
        assert_eq!(
            parse_inline_segments("`ok` tail `open"),
            vec![
                InlineSegment::Code("ok"),
                InlineSegment::Text(" tail `open"),
            ]
        );
        assert_eq!(
            parse_inline_segments("empty `` pair"),
            vec![
                InlineSegment::Text("empty "),
                InlineSegment::Text("``"),
                InlineSegment::Text(" pair"),
            ]
        );
    }
}
