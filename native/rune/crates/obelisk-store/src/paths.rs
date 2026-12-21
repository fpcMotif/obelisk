// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};

use crate::types::{ObeliskPaths, ObeliskStorageLayout};

fn resolve_lexical(path: &Path) -> PathBuf {
    let abs = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir()
            .unwrap_or_else(|_| PathBuf::from(std::path::MAIN_SEPARATOR_STR))
            .join(path)
    };
    let mut out = PathBuf::new();
    for comp in abs.components() {
        match comp {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            other => out.push(other.as_os_str()),
        }
    }
    if out.as_os_str().is_empty() {
        PathBuf::from(std::path::MAIN_SEPARATOR_STR)
    } else {
        out
    }
}

fn expand_tilde(value: &str, home: &Path) -> PathBuf {
    if value == "~" {
        return home.to_path_buf();
    }
    if let Some(rest) = value
        .strip_prefix("~/")
        .or_else(|| value.strip_prefix("~\\"))
    {
        let trimmed = rest.trim_start_matches(['/', '\\']);
        if trimmed.is_empty() {
            return home.to_path_buf();
        }
        return home.join(trimmed);
    }
    PathBuf::from(value)
}

fn absolute_env_path(
    value: Option<&str>,
    home: &Path,
    name: &str,
    expand_home: bool,
) -> Result<Option<PathBuf>, String> {
    let Some(raw) = value else {
        return Ok(None);
    };
    // Check trim().is_empty(), NOT trimming the value itself (tests/paths.test.mjs:176).
    if raw.trim().is_empty() {
        return Ok(None);
    }
    let candidate = if expand_home {
        expand_tilde(raw, home)
    } else {
        PathBuf::from(raw)
    };
    if !candidate.is_absolute() {
        if name == "OBELISK_HOME" {
            return Err("OBELISK_HOME must be an absolute path or begin with ~".to_string());
        }
        return Ok(None);
    }
    Ok(Some(resolve_lexical(&candidate)))
}

impl ObeliskPaths {
    pub fn resolve_from_process() -> Result<Self, String> {
        let home = std::env::var_os("HOME")
            .or_else(|| std::env::var_os("USERPROFILE"))
            .filter(|v| !v.is_empty())
            .map(PathBuf::from)
            .ok_or_else(|| "HOME directory is not set".to_string())?;
        let env_map: HashMap<String, String> = std::env::vars().collect();
        Self::resolve(
            &home,
            |key| env_map.get(key).map(String::as_str),
            |path| path.exists(),
        )
    }

    pub fn resolve<'a, E, F>(home_dir: &Path, env: E, path_exists: F) -> Result<Self, String>
    where
        E: Fn(&str) -> Option<&'a str>,
        F: Fn(&Path) -> bool,
    {
        let home = resolve_lexical(home_dir);
        let legacy_dir = home.join(".obelisk");
        let legacy_db_path = home.join(".claude").join("obelisk.sqlite");
        let configured_home = absolute_env_path(env("OBELISK_HOME"), &home, "OBELISK_HOME", true)?;

        let (layout, config_dir, data_dir) = if let Some(custom) = configured_home {
            (ObeliskStorageLayout::Custom, custom.clone(), custom)
        } else if path_exists(&legacy_dir) {
            // Existing ~/.obelisk wins over OBELISK_USE_XDG=1 (packages/core/src/paths.ts:74).
            (
                ObeliskStorageLayout::Legacy,
                legacy_dir.clone(),
                legacy_dir.clone(),
            )
        } else if env("OBELISK_USE_XDG") == Some("1") {
            let xdg_cfg =
                absolute_env_path(env("XDG_CONFIG_HOME"), &home, "XDG_CONFIG_HOME", false)?
                    .unwrap_or_else(|| home.join(".config"));
            let xdg_data = absolute_env_path(env("XDG_DATA_HOME"), &home, "XDG_DATA_HOME", false)?
                .unwrap_or_else(|| home.join(".local").join("share"));
            (
                ObeliskStorageLayout::Xdg,
                xdg_cfg.join("obelisk"),
                xdg_data.join("obelisk"),
            )
        } else {
            (
                ObeliskStorageLayout::Legacy,
                legacy_dir.clone(),
                legacy_dir.clone(),
            )
        };

        Ok(Self {
            layout,
            settings_path: config_dir.join("settings.json"),
            db_path: data_dir.join("obelisk.sqlite"),
            writer_lock_path: data_dir.join("writer.lock.sqlite"),
            recap_dir: data_dir.join("recap"),
            spotlight_marker_path: data_dir.join(".metadata_never_index"),
            config_dir,
            data_dir,
            legacy_dir,
            legacy_db_path,
        })
    }

    pub fn from_explicit_db_path(db_path: &Path) -> Self {
        let resolved_db = resolve_lexical(db_path);
        let data_dir = resolved_db
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .map(Path::to_path_buf)
            .unwrap_or_else(|| PathBuf::from("."));
        Self {
            layout: ObeliskStorageLayout::Custom,
            settings_path: data_dir.join("settings.json"),
            db_path: resolved_db.clone(),
            writer_lock_path: data_dir.join("writer.lock.sqlite"),
            recap_dir: data_dir.join("recap"),
            spotlight_marker_path: data_dir.join(".metadata_never_index"),
            config_dir: data_dir.clone(),
            data_dir: data_dir.clone(),
            legacy_dir: data_dir,
            legacy_db_path: resolved_db,
        }
    }
}
