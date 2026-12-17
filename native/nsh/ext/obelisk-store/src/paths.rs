// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Storage layout and path resolution matching `packages/core/src/paths.ts`.

use std::path::{Component, Path, PathBuf};

use crate::types::ResolvedPaths;

const LEGACY_STORAGE_DOC_URL: &str = "https://github.com/tommy0103/obelisk#advanced-configuration";

/// Lexically normalizes a path (resolving `.` and `..` without touching the filesystem),
/// matching Node's `path.resolve` while preserving whitespace inside directory names.
fn normalize_lexical(path: &Path) -> PathBuf {
    let base = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .unwrap_or_else(|_| PathBuf::from("/"))
            .join(path)
    };

    let mut out = PathBuf::new();
    let mut normal_depth: usize = 0;

    for comp in base.components() {
        match comp {
            Component::Prefix(prefix) => out.push(prefix.as_os_str()),
            Component::RootDir => out.push(comp.as_os_str()),
            Component::CurDir => {}
            Component::ParentDir => {
                if normal_depth > 0 {
                    out.pop();
                    normal_depth -= 1;
                }
            }
            Component::Normal(part) => {
                out.push(part);
                normal_depth += 1;
            }
        }
    }

    if out.as_os_str().is_empty() {
        PathBuf::from("/")
    } else {
        out
    }
}

/// Expands a leading `~`, `~/`, or `~\` against `home_dir`.
fn expand_tilde(value: &str, home_dir: &Path) -> PathBuf {
    if value == "~" {
        return home_dir.to_path_buf();
    }
    if let Some(rest) = value
        .strip_prefix("~/")
        .or_else(|| value.strip_prefix("~\\"))
    {
        let stripped = rest.trim_start_matches(['/', '\\']);
        if stripped.is_empty() {
            return home_dir.to_path_buf();
        }
        return home_dir.join(stripped);
    }
    PathBuf::from(value)
}

/// Validates and normalizes an environment directory variable without trimming
/// significant trailing spaces from directory names.
fn absolute_env_path(
    value: Option<&str>,
    home_dir: &Path,
    name: &str,
    expand_home: bool,
) -> Result<Option<PathBuf>, String> {
    let Some(raw) = value else {
        return Ok(None);
    };
    if raw.trim().is_empty() {
        return Ok(None);
    }

    let expanded = if expand_home {
        expand_tilde(raw, home_dir)
    } else {
        PathBuf::from(raw)
    };

    if !expanded.is_absolute() {
        if name == "OBELISK_HOME" {
            return Err("OBELISK_HOME must be an absolute path or begin with ~".to_string());
        }
        return Ok(None);
    }

    Ok(Some(normalize_lexical(&expanded)))
}

fn path_to_string(path: &Path) -> String {
    path.to_string_lossy().into_owned()
}

fn detect_home_dir() -> Option<PathBuf> {
    if let Some(home) = std::env::var_os("HOME")
        && !home.is_empty()
    {
        return Some(PathBuf::from(home));
    }
    if let Some(profile) = std::env::var_os("USERPROFILE")
        && !profile.is_empty()
    {
        return Some(PathBuf::from(profile));
    }
    if let (Some(drive), Some(path)) = (
        std::env::var_os("HOMEDRIVE"),
        std::env::var_os("HOMEPATH"),
    ) && !drive.is_empty()
        && !path.is_empty()
    {
        let mut combined = PathBuf::from(drive);
        combined.push(path);
        return Some(combined);
    }
    None
}

/// Resolves Obelisk storage paths using injected `home_dir`, environment lookup,
/// and path existence predicates (1:1 port of `resolveObeliskPaths` + `warnLegacyStorageIgnored`).
pub fn resolve_obelisk_paths_with(
    home_dir: &Path,
    get_env: impl Fn(&str) -> Option<String>,
    path_exists: impl Fn(&Path) -> bool,
) -> Result<ResolvedPaths, String> {
    let home = normalize_lexical(home_dir);
    let legacy_dir = home.join(".obelisk");
    let legacy_db_path = home.join(".claude").join("obelisk.sqlite");

    let configured_home = absolute_env_path(
        get_env("OBELISK_HOME").as_deref(),
        &home,
        "OBELISK_HOME",
        true,
    )?;

    let (layout, config_dir, data_dir) = if let Some(custom) = configured_home {
        ("custom".to_string(), custom.clone(), custom)
    } else if path_exists(&legacy_dir) {
        ("legacy".to_string(), legacy_dir.clone(), legacy_dir.clone())
    } else if get_env("OBELISK_USE_XDG").as_deref() == Some("1") {
        let config_base = absolute_env_path(
            get_env("XDG_CONFIG_HOME").as_deref(),
            &home,
            "XDG_CONFIG_HOME",
            false,
        )?
        .unwrap_or_else(|| home.join(".config"));

        let data_base = absolute_env_path(
            get_env("XDG_DATA_HOME").as_deref(),
            &home,
            "XDG_DATA_HOME",
            false,
        )?
        .unwrap_or_else(|| home.join(".local").join("share"));

        (
            "xdg".to_string(),
            config_base.join("obelisk"),
            data_base.join("obelisk"),
        )
    } else {
        ("legacy".to_string(), legacy_dir.clone(), legacy_dir.clone())
    };

    let settings_path = config_dir.join("settings.json");
    let db_path = data_dir.join("obelisk.sqlite");
    let writer_lock_path = data_dir.join("writer.lock.sqlite");
    let recap_dir = data_dir.join("recap");
    let metadata_never_index_path = data_dir.join(".metadata_never_index");

    let legacy_db_path_str = path_to_string(&legacy_db_path);
    let legacy_warning = if layout != "legacy"
        && normalize_lexical(&legacy_db_path) != normalize_lexical(&db_path)
        && path_exists(&legacy_db_path)
    {
        Some(format!(
            "Obelisk legacy database at {legacy_db_path_str} was not copied to the selected layout. Move it manually if needed; see {LEGACY_STORAGE_DOC_URL}"
        ))
    } else {
        None
    };

    Ok(ResolvedPaths {
        layout,
        config_dir: path_to_string(&config_dir),
        data_dir: path_to_string(&data_dir),
        settings_path: path_to_string(&settings_path),
        db_path: path_to_string(&db_path),
        writer_lock_path: path_to_string(&writer_lock_path),
        recap_dir: path_to_string(&recap_dir),
        legacy_dir: path_to_string(&legacy_dir),
        legacy_db_path: legacy_db_path_str,
        metadata_never_index_path: path_to_string(&metadata_never_index_path),
        legacy_warning,
    })
}

/// Resolves Obelisk paths from the current OS environment (`HOME`, `OBELISK_HOME`, `OBELISK_USE_XDG`, `XDG_*`).
pub fn resolve_default_paths() -> Result<ResolvedPaths, String> {
    let home = detect_home_dir()
        .ok_or_else(|| "Unable to determine user home directory (HOME is not set)".to_string())?;
    resolve_obelisk_paths_with(
        &home,
        |key| std::env::var(key).ok(),
        |path| path.exists(),
    )
}

/// Resolves Obelisk paths using an explicit `OBELISK_HOME` override string.
pub fn resolve_with_home_override(home_override: &str) -> Result<ResolvedPaths, String> {
    let home = match detect_home_dir() {
        Some(dir) => dir,
        None if !home_override.trim_start().starts_with('~') => PathBuf::from("/"),
        None => {
            return Err("Unable to determine user home directory (HOME is not set)".to_string());
        }
    };
    resolve_obelisk_paths_with(
        &home,
        |key| {
            if key == "OBELISK_HOME" {
                Some(home_override.to_string())
            } else {
                std::env::var(key).ok()
            }
        },
        |path| path.exists(),
    )
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::path::Path;

    use super::resolve_obelisk_paths_with;

    #[test]
    fn obelisk_home_has_highest_precedence_and_expands_tilde() {
        let env = HashMap::from([
            ("OBELISK_HOME", "~/portable/obelisk"),
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "/xdg/config"),
            ("XDG_DATA_HOME", "/xdg/data"),
        ]);
        let paths = resolve_obelisk_paths_with(
            Path::new("/home/probe"),
            |k| env.get(k).map(|v| (*v).to_string()),
            |p| p == Path::new("/home/probe/.obelisk"),
        )
        .expect("paths should resolve");

        assert_eq!(paths.layout, "custom");
        assert_eq!(paths.config_dir, "/home/probe/portable/obelisk");
        assert_eq!(paths.data_dir, "/home/probe/portable/obelisk");
        assert_eq!(
            paths.settings_path,
            "/home/probe/portable/obelisk/settings.json"
        );
        assert_eq!(paths.db_path, "/home/probe/portable/obelisk/obelisk.sqlite");
        assert_eq!(
            paths.writer_lock_path,
            "/home/probe/portable/obelisk/writer.lock.sqlite"
        );
        assert_eq!(paths.recap_dir, "/home/probe/portable/obelisk/recap");
        assert_eq!(
            paths.metadata_never_index_path,
            "/home/probe/portable/obelisk/.metadata_never_index"
        );
    }

    #[test]
    fn obelisk_home_rejects_relative_path() {
        let env = HashMap::from([("OBELISK_HOME", "portable/obelisk")]);
        let err = resolve_obelisk_paths_with(
            Path::new("/home/probe"),
            |k| env.get(k).map(|v| (*v).to_string()),
            |_| false,
        )
        .expect_err("relative OBELISK_HOME must fail");
        assert_eq!(err, "OBELISK_HOME must be an absolute path or begin with ~");
    }

    #[test]
    fn existing_legacy_directory_wins_over_xdg() {
        let env = HashMap::from([
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "/xdg/config"),
            ("XDG_DATA_HOME", "/xdg/data"),
        ]);
        let paths = resolve_obelisk_paths_with(
            Path::new("/home/probe"),
            |k| env.get(k).map(|v| (*v).to_string()),
            |p| p == Path::new("/home/probe/.obelisk"),
        )
        .expect("paths should resolve");

        assert_eq!(paths.layout, "legacy");
        assert_eq!(paths.config_dir, "/home/probe/.obelisk");
        assert_eq!(paths.data_dir, "/home/probe/.obelisk");
    }

    #[test]
    fn xdg_splits_config_and_data_and_falls_back_on_relative_or_blank() {
        let env = HashMap::from([
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "relative/config"),
            ("XDG_DATA_HOME", ""),
        ]);
        let paths = resolve_obelisk_paths_with(
            Path::new("/home/probe"),
            |k| env.get(k).map(|v| (*v).to_string()),
            |_| false,
        )
        .expect("paths should resolve");

        assert_eq!(paths.layout, "xdg");
        assert_eq!(paths.config_dir, "/home/probe/.config/obelisk");
        assert_eq!(paths.data_dir, "/home/probe/.local/share/obelisk");
    }

    #[test]
    fn xdg_requires_strict_one_and_preserves_trailing_spaces() {
        let non_one = HashMap::from([("OBELISK_USE_XDG", "true")]);
        let legacy = resolve_obelisk_paths_with(
            Path::new("/home/probe"),
            |k| non_one.get(k).map(|v| (*v).to_string()),
            |_| false,
        )
        .expect("paths should resolve");
        assert_eq!(legacy.layout, "legacy");

        let custom_space = HashMap::from([("OBELISK_HOME", "/portable/obelisk ")]);
        let custom = resolve_obelisk_paths_with(
            Path::new("/home/probe"),
            |k| custom_space.get(k).map(|v| (*v).to_string()),
            |_| false,
        )
        .expect("paths should resolve");
        assert_eq!(custom.data_dir, "/portable/obelisk ");

        let xdg_space = HashMap::from([
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "/xdg/config "),
            ("XDG_DATA_HOME", "/xdg/data "),
        ]);
        let xdg = resolve_obelisk_paths_with(
            Path::new("/home/probe"),
            |k| xdg_space.get(k).map(|v| (*v).to_string()),
            |_| false,
        )
        .expect("paths should resolve");
        assert_eq!(xdg.config_dir, "/xdg/config /obelisk");
        assert_eq!(xdg.data_dir, "/xdg/data /obelisk");
    }

    #[test]
    fn legacy_warning_emitted_only_for_non_legacy_when_claude_db_exists() {
        let env = HashMap::from([("OBELISK_HOME", "/portable/obelisk")]);
        let with_warn = resolve_obelisk_paths_with(
            Path::new("/home/probe"),
            |k| env.get(k).map(|v| (*v).to_string()),
            |p| p == Path::new("/home/probe/.claude/obelisk.sqlite"),
        )
        .expect("paths should resolve");
        assert!(
            with_warn
                .legacy_warning
                .as_deref()
                .is_some_and(|w| w.contains("https://github.com/tommy0103/obelisk#advanced-configuration"))
        );

        let no_warn = resolve_obelisk_paths_with(
            Path::new("/home/probe"),
            |k| env.get(k).map(|v| (*v).to_string()),
            |p| p == Path::new("/home/probe/.obelisk"),
        )
        .expect("paths should resolve");
        assert_eq!(no_warn.legacy_warning, None);
    }
}
