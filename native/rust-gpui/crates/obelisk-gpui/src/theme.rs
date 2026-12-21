// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::time::{SystemTime, UNIX_EPOCH};

use gpui::{Rgba, rgb};

// Calm, exact, auditable palette (PRODUCT.md)
pub const BG_APP: u32 = 0x0a0b14;
pub const BG_PANEL: u32 = 0x0f111f;
pub const BG_CARD: u32 = 0x141729;
pub const BG_CODE: u32 = 0x0c0e1a;
pub const BG_HOVER: u32 = 0x1a1e35;
pub const BG_SELECTED: u32 = 0x212644;
pub const BORDER_HAIRLINE: u32 = 0x232741;

pub const ACCENT: u32 = 0xa855f7;
pub const ACCENT_DEEP: u32 = 0x8b5cf6;
pub const ACCENT_SOFT_BG: u32 = 0x201538;

// WCAG AA contrast foregrounds on #0a0b14 / #0f111f / #141729
pub const FG_PRIMARY: u32 = 0xeef0f8;
pub const FG_MUTED: u32 = 0x949bb8;
pub const FG_SUBTLE: u32 = 0x636b8a;

pub const DIFF_ADD_BG: u32 = 0x0e291e;
pub const DIFF_ADD_FG: u32 = 0x4ade80;
pub const DIFF_DEL_BG: u32 = 0x2d1219;
pub const DIFF_DEL_FG: u32 = 0xf87171;

pub const WARNING_FG: u32 = 0xfbbf24;
pub const WARNING_BG: u32 = 0x291f0c;

// Obelisk session age bar palette matching SessionList.vue
pub const AGE_LT_7D: u32 = 0xa855f7;
pub const AGE_LT_30D: u32 = 0x6366f1;
pub const AGE_LT_90D: u32 = 0x64748b;
pub const AGE_OLDER: u32 = 0x475569;

const SECS_PER_DAY: i64 = 86_400;

#[cfg(target_os = "macos")]
pub fn mono_font_family() -> &'static str {
    "Menlo"
}

#[cfg(not(target_os = "macos"))]
pub fn mono_font_family() -> &'static str {
    "Monospace"
}

pub fn now_unix_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Returns the Obelisk age-indicator bar color matching `SessionList.vue`:
/// `<7d` `#a855f7`, `<30d` `#6366f1`, `<90d` `#64748b`, older `#475569`.
pub fn obelisk_age_color(iso_timestamp: Option<&str>) -> Rgba {
    rgb(obelisk_age_hex_at(iso_timestamp, now_unix_secs()))
}

pub fn obelisk_age_hex_at(iso_timestamp: Option<&str>, now_secs: i64) -> u32 {
    let Some(ts_secs) = iso_timestamp.and_then(parse_iso_unix_secs) else {
        return AGE_OLDER;
    };
    let age_secs = (now_secs - ts_secs).max(0);
    if age_secs < 7 * SECS_PER_DAY {
        AGE_LT_7D
    } else if age_secs < 30 * SECS_PER_DAY {
        AGE_LT_30D
    } else if age_secs < 90 * SECS_PER_DAY {
        AGE_LT_90D
    } else {
        AGE_OLDER
    }
}

/// Parses ISO-8601 / RFC-3339 timestamps (`YYYY-MM-DDTHH:MM:SS[.sss][Z|±HH:MM]`,
/// space-separated SQLite timestamps, or numeric epoch seconds/milliseconds) into Unix seconds.
pub fn parse_iso_unix_secs(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    if s.bytes().all(|b| b.is_ascii_digit()) {
        let val: i64 = s.parse().ok()?;
        return Some(if val > 10_000_000_000 { val / 1000 } else { val });
    }
    if s.len() < 10 {
        return None;
    }
    let bytes = s.as_bytes();
    if bytes[4] != b'-' || bytes[7] != b'-' {
        return None;
    }
    let year: i64 = s.get(0..4)?.parse().ok()?;
    let month: u32 = s.get(5..7)?.parse().ok()?;
    let day: u32 = s.get(8..10)?.parse().ok()?;
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return None;
    }

    let days = days_from_civil(year, month, day);
    if s.len() == 10 {
        return Some(days * SECS_PER_DAY);
    }

    let sep = bytes[10];
    if sep != b'T' && sep != b't' && sep != b' ' {
        return None;
    }
    let rest = s.get(11..)?;
    if rest.len() < 5 {
        return None;
    }
    let hour: i64 = rest.get(0..2)?.parse().ok()?;
    if rest.as_bytes()[2] != b':' {
        return None;
    }
    let minute: i64 = rest.get(3..5)?.parse().ok()?;
    let mut idx = 5;
    let mut second: i64 = 0;
    if idx < rest.len() && rest.as_bytes()[idx] == b':' {
        second = rest.get(idx + 1..idx + 3)?.parse().ok()?;
        idx += 3;
    }
    if idx < rest.len() && rest.as_bytes()[idx] == b'.' {
        idx += 1;
        while idx < rest.len() && rest.as_bytes()[idx].is_ascii_digit() {
            idx += 1;
        }
    }

    let mut tz_offset_secs: i64 = 0;
    let tz = rest.get(idx..)?.trim();
    if !tz.is_empty() && tz != "Z" && tz != "z" {
        let sign = match tz.as_bytes().first().copied() {
            Some(b'+') => 1,
            Some(b'-') => -1,
            _ => return None,
        };
        let tz_body = tz.get(1..)?;
        let (tz_h, tz_m) = if let Some((h, m)) = tz_body.split_once(':') {
            (h.parse::<i64>().ok()?, m.parse::<i64>().ok()?)
        } else if tz_body.len() == 4 {
            (
                tz_body.get(0..2)?.parse::<i64>().ok()?,
                tz_body.get(2..4)?.parse::<i64>().ok()?,
            )
        } else if tz_body.len() == 2 {
            (tz_body.parse::<i64>().ok()?, 0)
        } else {
            return None;
        };
        tz_offset_secs = sign * (tz_h * 3600 + tz_m * 60);
    }

    Some(days * SECS_PER_DAY + hour * 3600 + minute * 60 + second - tz_offset_secs)
}

/// Howard Hinnant's civil-to-days algorithm (days relative to 1970-01-01).
fn days_from_civil(year: i64, month: u32, day: u32) -> i64 {
    let y = year - i64::from(month <= 2);
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u32;
    let m = month;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + i64::from(doe) - 719_468
}

pub fn format_timestamp_short(raw: Option<&str>) -> String {
    let Some(s) = raw.map(str::trim).filter(|s| !s.is_empty()) else {
        return "—".to_string();
    };
    if s.len() >= 16 && s.as_bytes()[4] == b'-' && s.as_bytes()[7] == b'-' {
        let date = &s[0..10];
        let time = &s[11..16];
        return format!("{date} {time}");
    }
    s.chars().take(19).collect()
}

pub fn format_relative_age(raw: Option<&str>) -> String {
    let Some(ts) = raw.and_then(parse_iso_unix_secs) else {
        return "—".to_string();
    };
    let delta = (now_unix_secs() - ts).max(0);
    if delta < 60 {
        "just now".to_string()
    } else if delta < 3600 {
        format!("{}m ago", delta / 60)
    } else if delta < SECS_PER_DAY {
        format!("{}h ago", delta / 3600)
    } else if delta < 30 * SECS_PER_DAY {
        format!("{}d ago", delta / SECS_PER_DAY)
    } else if delta < 365 * SECS_PER_DAY {
        format!("{}mo ago", delta / (30 * SECS_PER_DAY))
    } else {
        format!("{}y ago", delta / (365 * SECS_PER_DAY))
    }
}

pub fn format_bytes(bytes: u64) -> String {
    const KIB: f64 = 1024.0;
    const MIB: f64 = 1024.0 * 1024.0;
    const GIB: f64 = 1024.0 * 1024.0 * 1024.0;
    let b = bytes as f64;
    if bytes < 1024 {
        format!("{bytes} B")
    } else if b < MIB {
        format!("{:.1} KiB", b / KIB)
    } else if b < GIB {
        format!("{:.2} MiB", b / MIB)
    } else {
        format!("{:.2} GiB", b / GIB)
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

pub fn format_tokens(tokens: i64) -> String {
    if tokens >= 1_000_000 {
        format!("{:.2}M tok", tokens as f64 / 1_000_000.0)
    } else if tokens >= 1_000 {
        format!("{:.1}k tok", tokens as f64 / 1_000.0)
    } else {
        format!("{tokens} tok")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_iso_timestamps_and_buckets_obelisk_age_colors() {
        let base = parse_iso_unix_secs("2026-12-17T12:00:00Z").expect("valid iso");
        let two_days_ago = parse_iso_unix_secs("2026-12-15T12:00:00.250Z");
        assert!(two_days_ago.is_some());

        assert_eq!(
            obelisk_age_hex_at(Some("2026-12-15T12:00:00Z"), base),
            AGE_LT_7D
        );
        assert_eq!(
            obelisk_age_hex_at(Some("2026-12-01T12:00:00Z"), base),
            AGE_LT_30D
        );
        assert_eq!(
            obelisk_age_hex_at(Some("2026-10-15T12:00:00Z"), base),
            AGE_LT_90D
        );
        assert_eq!(
            obelisk_age_hex_at(Some("2026-06-01T12:00:00Z"), base),
            AGE_OLDER
        );
        assert_eq!(obelisk_age_hex_at(None, base), AGE_OLDER);
    }

    #[test]
    fn formats_units_cleanly() {
        assert_eq!(format_bytes(512), "512 B");
        assert_eq!(format_bytes(16 * 1024), "16.0 KiB");
        assert_eq!(format_duration_ms(420), "420ms");
        assert_eq!(format_duration_ms(2_500), "2.5s");
        assert_eq!(format_tokens(14_200), "14.2k tok");
    }
}
