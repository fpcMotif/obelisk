// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::borrow::Cow;
use std::time::{SystemTime, UNIX_EPOCH};

use rune::{Color, Cx, El, hex, row, text};
use rune_kit::Kit;

#[derive(Debug, Clone, Copy)]
pub struct ObeliskTokens {
    pub sidebar_bg: Color,
    pub code_bg: Color,
    pub accent: Color,
    pub accent_bright: Color,
    pub accent_soft: Color,
    pub user_bubble_bg: Color,
    pub user_bubble_border: Color,
    pub asst_bubble_bg: Color,
    pub asst_bubble_border: Color,
    pub skill_fg: Color,
    pub skill_bg: Color,
    pub skill_border: Color,
    pub workflow_fg: Color,
    pub workflow_bg: Color,
    pub workflow_border: Color,
    pub diff_add_fg: Color,
    pub diff_add_bg: Color,
    pub diff_del_fg: Color,
    pub diff_del_bg: Color,
}

#[inline]
pub fn must_hex(code: &str) -> Color {
    hex(code).unwrap_or(Color::TRANSPARENT)
}

pub fn resolve_dark<S>(scheme: rune::ColorScheme, cx: &Cx<S>) -> bool {
    match scheme {
        rune::ColorScheme::Dark => true,
        rune::ColorScheme::Light => false,
        rune::ColorScheme::System => cx.system_dark(),
    }
}

pub fn obelisk_tokens(dark: bool) -> ObeliskTokens {
    if dark {
        ObeliskTokens {
            sidebar_bg: must_hex("#080910"),
            code_bg: must_hex("#07090f"),
            accent: must_hex("#a78bfa"),
            accent_bright: must_hex("#c4b5fd"),
            accent_soft: must_hex("#1d1a2f"),
            user_bubble_bg: must_hex("#161526"),
            user_bubble_border: must_hex("#27223e"),
            asst_bubble_bg: must_hex("#10111a"),
            asst_bubble_border: must_hex("#1c1e2d"),
            skill_fg: must_hex("#67e8f9"),
            skill_bg: must_hex("#0b1f29"),
            skill_border: must_hex("#154659"),
            workflow_fg: must_hex("#fbbf24"),
            workflow_bg: must_hex("#221a0d"),
            workflow_border: must_hex("#543a12"),
            diff_add_fg: must_hex("#4ade80"),
            diff_add_bg: must_hex("#0d2318"),
            diff_del_fg: must_hex("#f87171"),
            diff_del_bg: must_hex("#291217"),
        }
    } else {
        ObeliskTokens {
            sidebar_bg: must_hex("#eef1f7"),
            code_bg: must_hex("#f3f5fa"),
            accent: must_hex("#6d28d9"),
            accent_bright: must_hex("#5b21b6"),
            accent_soft: must_hex("#ede6ff"),
            user_bubble_bg: must_hex("#f2edff"),
            user_bubble_border: must_hex("#d8cbfc"),
            asst_bubble_bg: must_hex("#ffffff"),
            asst_bubble_border: must_hex("#e2e6f0"),
            skill_fg: must_hex("#0e7490"),
            skill_bg: must_hex("#ecfeff"),
            skill_border: must_hex("#a5f3fc"),
            workflow_fg: must_hex("#b45309"),
            workflow_bg: must_hex("#fffbeb"),
            workflow_border: must_hex("#fde68a"),
            diff_add_fg: must_hex("#166534"),
            diff_add_bg: must_hex("#dcfce7"),
            diff_del_fg: must_hex("#991b1b"),
            diff_del_bg: must_hex("#fee2e2"),
        }
    }
}

pub fn obelisk_kit(dark: bool) -> Kit {
    let base = rune_theme_opencode::kit(dark);
    let mut c = base.c;
    if dark {
        c.page = must_hex("#0a0b14");
        c.bg_base = must_hex("#0a0b14");
        c.bg_deep = must_hex("#080910");
        c.layer_01 = must_hex("#10111a");
        c.layer_02 = must_hex("#161824");
        c.layer_03 = must_hex("#1e2030");
        c.surface_base = must_hex("#10111a");
        c.surface_raised_base = must_hex("#151724");
        c.text_strong = must_hex("#f4f4f8");
        c.text_base = must_hex("#ebebf0");
        c.text_muted = must_hex("#9496a8");
        c.text_faint = must_hex("#66687a");
        c.bg_accent = must_hex("#a78bfa");
        c.text_accent = must_hex("#c4b5fd");
        c.icon_accent = must_hex("#a78bfa");
        c.border_focus = must_hex("#a78bfa");
        c.border_weak = must_hex("#181a26");
        c.border_muted = must_hex("#1e2030");
        c.border_base = must_hex("#272a3d");
        c.border_strong = must_hex("#383c57");
    } else {
        c.page = must_hex("#f8f9fc");
        c.bg_base = must_hex("#f8f9fc");
        c.bg_deep = must_hex("#eef1f7");
        c.layer_01 = must_hex("#ffffff");
        c.layer_02 = must_hex("#f1f3f9");
        c.layer_03 = must_hex("#e6eaf3");
        c.surface_base = must_hex("#ffffff");
        c.surface_raised_base = must_hex("#ffffff");
        c.text_strong = must_hex("#0c0e1a");
        c.text_base = must_hex("#111322");
        c.text_muted = must_hex("#525870");
        c.text_faint = must_hex("#767d96");
        c.bg_accent = must_hex("#6d28d9");
        c.text_accent = must_hex("#5b21b6");
        c.icon_accent = must_hex("#6d28d9");
        c.border_focus = must_hex("#6d28d9");
        c.border_weak = must_hex("#e2e6f0");
        c.border_muted = must_hex("#d8dde9");
        c.border_base = must_hex("#cfd5e4");
        c.border_strong = must_hex("#b3bdd1");
    }
    Kit {
        c,
        blend_over: Some(c.bg_base),
        ..base.clone()
    }
}

pub fn provider_brand_hex(source: &str) -> &'static str {
    match source {
        "claude" => "#d97757",
        "codex" => "#10a37f",
        "pi" => "#f59e0b",
        "kimi" => "#6d6afc",
        "opencode" => "#0ea5e9",
        "antigravity" => "#1a73e8",
        "antigravity-cli" => "#4f8cff",
        "codexhost-antigravity" => "#6784ff",
        "copilot" => "#8957e5",
        "deepseek" => "#4d6bfe",
        "dsbot" => "#06b6d4",
        "devin" => "#14b8a6",
        "hermes" => "#ffd700",
        "kiro" => "#9046ff",
        "minimax" => "#f43f5e",
        "omp" => "#8b5cf6",
        "zcode" => "#3b82f6",
        _ => "#8b8b93",
    }
}

pub fn provider_brand_color(source: &str) -> Color {
    must_hex(provider_brand_hex(source))
}

pub fn provider_display_label(source: &str) -> Cow<'static, str> {
    match source {
        "claude" => Cow::Borrowed("Claude Code"),
        "codex" => Cow::Borrowed("Codex"),
        "pi" => Cow::Borrowed("Pi"),
        "kimi" => Cow::Borrowed("Kimi Code"),
        "opencode" => Cow::Borrowed("OpenCode"),
        "antigravity" => Cow::Borrowed("Antigravity"),
        "antigravity-cli" => Cow::Borrowed("Antigravity CLI"),
        "codexhost-antigravity" => Cow::Borrowed("CodexHost Antigravity"),
        "copilot" => Cow::Borrowed("GitHub Copilot"),
        "deepseek" => Cow::Borrowed("DeepSeek Harness"),
        "dsbot" => Cow::Borrowed("DS Bot"),
        "devin" => Cow::Borrowed("Devin"),
        "hermes" => Cow::Borrowed("Hermes Agent"),
        "kiro" => Cow::Borrowed("Kiro"),
        "minimax" => Cow::Borrowed("MiniMax Code"),
        "omp" => Cow::Borrowed("Oh My Pi"),
        "zcode" => Cow::Borrowed("ZCode"),
        "" => Cow::Borrowed("Unknown"),
        other => {
            let mut out = String::with_capacity(other.len());
            for (idx, part) in other
                .split(['-', '_'])
                .filter(|p| !p.is_empty())
                .enumerate()
            {
                if idx > 0 {
                    out.push(' ');
                }
                let mut chars = part.chars();
                if let Some(first) = chars.next() {
                    for up in first.to_uppercase() {
                        out.push(up);
                    }
                    out.push_str(chars.as_str());
                }
            }
            if out.is_empty() {
                Cow::Owned(other.to_owned())
            } else {
                Cow::Owned(out)
            }
        }
    }
}

pub fn render_provider_badge(source: &str, k: &Kit) -> El {
    let brand = provider_brand_color(source);
    let bg = brand.alpha(if k.dark { 0.16 } else { 0.12 });
    let border = brand.alpha(if k.dark { 0.36 } else { 0.28 });
    // Ensure WCAG AA legible foreground in both dark & light themes
    let fg = if !k.dark && source == "hermes" {
        must_hex("#854d0e")
    } else if k.dark {
        k.c.text_base
    } else {
        k.c.text_strong
    };
    row()
        .px(6.0)
        .py(2.0)
        .gap(5.0)
        .center_y()
        .radius(k.radius.sm)
        .fill(bg)
        .border(1.0, border)
        .child(rune::el().size(6.0, 6.0).radius(3.0).fill(brand))
        .child(text(source.to_owned()).font(k.ty.small_medium).color(fg))
}

/// Computes the 3px logarithmic Obelisk session age bar height (`4..=36` pt) and color.
pub fn session_age_bar(timestamp: Option<&str>, now_epoch_ms: f64) -> (f32, Color) {
    let age_days = timestamp
        .and_then(parse_iso_to_epoch_ms)
        .map(|ts_ms| ((now_epoch_ms - ts_ms).max(0.0)) / 86_400_000.0)
        .unwrap_or(0.0);

    let ratio = ((1.0 + age_days).ln() / 366.0_f64.ln()).clamp(0.0, 1.0);
    let height = ((ratio * 36.0).round() as f32).clamp(4.0, 36.0);
    let color = if age_days < 7.0 {
        must_hex("#a855f7")
    } else if age_days < 30.0 {
        must_hex("#6366f1")
    } else if age_days < 90.0 {
        must_hex("#64748b")
    } else {
        must_hex("#475569")
    };
    (height, color)
}

pub fn current_epoch_ms() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs_f64() * 1000.0)
        .unwrap_or(1_764_200_000_000.0)
}

/// Minimal zero-dependency ISO-8601 (`YYYY-MM-DDTHH:MM:SS[.sss]Z`) parser to Unix epoch ms.
pub fn parse_iso_to_epoch_ms(iso: &str) -> Option<f64> {
    let s = iso.trim();
    if s.len() < 10 {
        return None;
    }
    let year: i64 = s.get(0..4)?.parse().ok()?;
    let month: u32 = s.get(5..7)?.parse().ok()?;
    let day: u32 = s.get(8..10)?.parse().ok()?;
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return None;
    }
    let days = days_from_civil(year, month, day)?;
    let mut hour: i64 = 0;
    let mut min: i64 = 0;
    let mut sec: i64 = 0;
    let mut millis: f64 = 0.0;
    if s.len() >= 16 {
        hour = s.get(11..13).and_then(|v| v.parse().ok()).unwrap_or(0);
        min = s.get(14..16).and_then(|v| v.parse().ok()).unwrap_or(0);
    }
    if s.len() >= 19 {
        sec = s.get(17..19).and_then(|v| v.parse().ok()).unwrap_or(0);
    }
    if let Some(rest) = s.get(19..)
        && let Some(after_dot) = rest.strip_prefix('.')
    {
        let digits: String = after_dot
            .chars()
            .take_while(|c| c.is_ascii_digit())
            .collect();
        if !digits.is_empty()
            && let Ok(val) = digits.parse::<f64>()
        {
            let scale = 10_f64.powi(3 - digits.len() as i32);
            millis = val * scale;
        }
    }
    let total_secs = days * 86_400 + hour * 3600 + min * 60 + sec;
    Some(total_secs as f64 * 1000.0 + millis)
}

fn days_from_civil(y: i64, m: u32, d: u32) -> Option<i64> {
    let y = y - i64::from(m <= 2);
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u32;
    let m_adj = if m > 2 { m - 3 } else { m + 9 };
    let doy = (153 * m_adj + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    Some(era * 146_097 + i64::from(doe) - 719_468)
}

fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u32;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
    let y = i64::from(yoe) + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (y + i64::from(m <= 2), m, d)
}

pub fn format_short_timestamp(iso: Option<&str>) -> String {
    let Some(raw) = iso.map(str::trim).filter(|s| !s.is_empty()) else {
        return "—".to_owned();
    };
    if raw.len() >= 16
        && raw
            .as_bytes()
            .get(10)
            .is_some_and(|&b| b == b'T' || b == b' ')
    {
        return format!("{} {}", &raw[0..10], &raw[11..16]);
    }
    raw.chars().take(19).collect()
}

pub fn format_clock_time(iso: Option<&str>) -> String {
    let Some(raw) = iso.map(str::trim).filter(|s| !s.is_empty()) else {
        return String::new();
    };
    if raw.len() >= 19
        && raw
            .as_bytes()
            .get(10)
            .is_some_and(|&b| b == b'T' || b == b' ')
    {
        return raw[11..19].to_owned();
    }
    if raw.len() >= 16
        && raw
            .as_bytes()
            .get(10)
            .is_some_and(|&b| b == b'T' || b == b' ')
    {
        return raw[11..16].to_owned();
    }
    raw.to_owned()
}

pub fn format_epoch_ms(ms: Option<f64>) -> String {
    let Some(ms) = ms.filter(|v| v.is_finite() && *v > 0.0) else {
        return "Not recorded".to_owned();
    };
    let total_secs = (ms / 1000.0).floor() as i64;
    let days = total_secs.div_euclid(86_400);
    let rem = total_secs.rem_euclid(86_400);
    let (year, month, day) = civil_from_days(days);
    let hour = rem / 3600;
    let min = (rem % 3600) / 60;
    let sec = rem % 60;
    format!("{year:04}-{month:02}-{day:02} {hour:02}:{min:02}:{sec:02} UTC")
}

pub fn format_bytes(bytes: u64) -> String {
    const KIB: f64 = 1024.0;
    const MIB: f64 = 1024.0 * 1024.0;
    const GIB: f64 = 1024.0 * 1024.0 * 1024.0;
    let b = bytes as f64;
    if bytes >= 1024 * 1024 * 1024 {
        format!("{:.2} GiB", b / GIB)
    } else if bytes >= 1024 * 1024 {
        let mib = b / MIB;
        if (mib - mib.round()).abs() < 0.05 {
            format!("{:.0} MiB", mib)
        } else {
            format!("{:.1} MiB", mib)
        }
    } else if bytes >= 1024 {
        format!("{:.1} KiB", b / KIB)
    } else {
        format!("{bytes} B")
    }
}

pub fn format_duration_ms(ms: i64) -> String {
    if ms < 1000 {
        format!("{ms}ms")
    } else if ms < 60_000 {
        format!("{:.1}s", ms as f64 / 1000.0)
    } else {
        let mins = ms / 60_000;
        let secs = (ms % 60_000) / 1000;
        format!("{mins}m {secs}s")
    }
}
