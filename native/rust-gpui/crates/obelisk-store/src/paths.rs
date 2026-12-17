// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};
use serde::{Deserialize, Serialize};
use thiserror::Error;

const LEGACY_STORAGE_DOC_URL: &str =
    "https://github.com/tommy0103/obelisk#advanced-configuration";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ObeliskStorageLayout {
    Custom,
    Legacy,
    Xdg,
}

impl ObeliskStorageLayout {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Custom => "custom",
            Self::Legacy => "legacy",
            Self::Xdg => "xdg",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ObeliskPaths {
    pub layout: ObeliskStorageLayout,
    pub config_dir: PathBuf,
    pub data_dir: PathBuf,
    pub settings_path: PathBuf,
    pub db_path: PathBuf,
    pub writer_lock_path: PathBuf,
    pub recap_dir: PathBuf,
    pub legacy_dir: PathBuf,
    pub legacy_db_path: PathBuf,
}

#[derive(Debug, Error, PartialEq, Eq)]
pub enum ResolvePathsError {
    #[error("OBELISK_HOME must be an absolute path or begin with ~")]
    RelativeObeliskHome,
    #[error("Home directory could not be determined from environment")]
    MissingHomeDir,
}

fn normalize_lexical_path(path: &Path) -> PathBuf {
    let mut components: Vec<Component<'_>> = Vec::new();
    for comp in path.components() {
        match comp {
            Component::Prefix(_) | Component::RootDir => {
                components.push(comp);
            }
            Component::CurDir => {}
            Component::ParentDir => match components.last() {
                Some(Component::Normal(_)) => {
                    components.pop();
                }
                Some(Component::RootDir | Component::Prefix(_)) => {}
                _ => {
                    components.push(comp);
                }
            },
            Component::Normal(_) => {
                components.push(comp);
            }
        }
    }
    if components.is_empty() {
        return PathBuf::from(".");
    }
    let mut out = PathBuf::new();
    for comp in components {
        out.push(comp.as_os_str());
    }
    out
}

fn expand_tilde(value: &str, home_dir: &Path) -> PathBuf {
    if value == "~" {
        return home_dir.to_path_buf();
    }
    if let Some(rest) = value
        .strip_prefix("~/")
        .or_else(|| value.strip_prefix("~\\"))
    {
        let trimmed_sep = rest.trim_start_matches(['/', '\\']);
        if trimmed_sep.is_empty() {
            return home_dir.to_path_buf();
        }
        return home_dir.join(trimmed_sep);
    }
    PathBuf::from(value)
}

fn absolute_env_path(
    value: Option<&str>,
    home_dir: &Path,
    is_obelisk_home: bool,
    expand_home: bool,
) -> Result<Option<PathBuf>, ResolvePathsError> {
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
        if is_obelisk_home {
            return Err(ResolvePathsError::RelativeObeliskHome);
        }
        return Ok(None);
    }
    Ok(Some(normalize_lexical_path(&expanded)))
}

pub fn resolve_default_obelisk_paths() -> Result<ObeliskPaths, ResolvePathsError> {
    let env_map: HashMap<String, String> = std::env::vars().collect();
    let home = env_map
        .get("HOME")
        .filter(|v| !v.trim().is_empty())
        .or_else(|| env_map.get("USERPROFILE").filter(|v| !v.trim().is_empty()))
        .ok_or(ResolvePathsError::MissingHomeDir)?;
    resolve_obelisk_paths(Path::new(home), &env_map, |p| p.exists())
}

pub fn resolve_obelisk_paths<F>(
    home_dir: &Path,
    env: &HashMap<String, String>,
    path_exists: F,
) -> Result<ObeliskPaths, ResolvePathsError>
where
    F: Fn(&Path) -> bool,
{
    let home = if home_dir.is_absolute() {
        normalize_lexical_path(home_dir)
    } else {
        let base = std::env::current_dir().unwrap_or_else(|_| PathBuf::from("/"));
        normalize_lexical_path(&base.join(home_dir))
    };

    let legacy_dir = home.join(".obelisk");
    let legacy_db_path = home.join(".claude").join("obelisk.sqlite");
    let configured_home = absolute_env_path(
        env.get("OBELISK_HOME").map(String::as_str),
        &home,
        true,
        true,
    )?;

    let (layout, config_dir, data_dir) = if let Some(custom_dir) = configured_home {
        (
            ObeliskStorageLayout::Custom,
            custom_dir.clone(),
            custom_dir,
        )
    } else if path_exists(&legacy_dir) {
        (
            ObeliskStorageLayout::Legacy,
            legacy_dir.clone(),
            legacy_dir.clone(),
        )
    } else if env.get("OBELISK_USE_XDG").map(String::as_str) == Some("1") {
        let xdg_config_base = absolute_env_path(
            env.get("XDG_CONFIG_HOME").map(String::as_str),
            &home,
            false,
            false,
        )?
        .unwrap_or_else(|| home.join(".config"));
        let xdg_data_base = absolute_env_path(
            env.get("XDG_DATA_HOME").map(String::as_str),
            &home,
            false,
            false,
        )?
        .unwrap_or_else(|| home.join(".local").join("share"));
        (
            ObeliskStorageLayout::Xdg,
            xdg_config_base.join("obelisk"),
            xdg_data_base.join("obelisk"),
        )
    } else {
        (
            ObeliskStorageLayout::Legacy,
            legacy_dir.clone(),
            legacy_dir.clone(),
        )
    };

    Ok(ObeliskPaths {
        layout,
        settings_path: config_dir.join("settings.json"),
        db_path: data_dir.join("obelisk.sqlite"),
        writer_lock_path: data_dir.join("writer.lock.sqlite"),
        recap_dir: data_dir.join("recap"),
        config_dir,
        data_dir,
        legacy_dir,
        legacy_db_path,
    })
}

pub fn warn_legacy_storage_ignored<F>(paths: &ObeliskPaths, path_exists: F) -> Option<String>
where
    F: Fn(&Path) -> bool,
{
    if paths.layout == ObeliskStorageLayout::Legacy {
        return None;
    }
    if normalize_lexical_path(&paths.legacy_db_path) == normalize_lexical_path(&paths.db_path) {
        return None;
    }
    if !path_exists(&paths.legacy_db_path) {
        return None;
    }
    Some(format!(
        "Obelisk legacy database at {} was not copied to the selected layout. Move it manually if needed; see {LEGACY_STORAGE_DOC_URL}",
        paths.legacy_db_path.display()
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn env_from(pairs: &[(&str, &str)]) -> HashMap<String, String> {
        pairs
            .iter()
            .map(|(k, v)| ((*k).to_string(), (*v).to_string()))
            .collect()
    }

    #[test]
    fn obelisk_home_has_highest_precedence_and_expands_leading_tilde() {
        let env = env_from(&[
            ("OBELISK_HOME", "~/portable/obelisk"),
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "/xdg/config"),
            ("XDG_DATA_HOME", "/xdg/data"),
        ]);
        let paths = resolve_obelisk_paths(Path::new("/home/probe"), &env, |p| {
            p == Path::new("/home/probe/.obelisk")
        })
        .expect("should resolve custom OBELISK_HOME");

        assert_eq!(paths.layout, ObeliskStorageLayout::Custom);
        assert_eq!(paths.layout.as_str(), "custom");
        assert_eq!(paths.config_dir, PathBuf::from("/home/probe/portable/obelisk"));
        assert_eq!(paths.data_dir, PathBuf::from("/home/probe/portable/obelisk"));
        assert_eq!(
            paths.settings_path,
            PathBuf::from("/home/probe/portable/obelisk/settings.json")
        );
        assert_eq!(
            paths.db_path,
            PathBuf::from("/home/probe/portable/obelisk/obelisk.sqlite")
        );
        assert_eq!(
            paths.writer_lock_path,
            PathBuf::from("/home/probe/portable/obelisk/writer.lock.sqlite")
        );
        assert_eq!(
            paths.recap_dir,
            PathBuf::from("/home/probe/portable/obelisk/recap")
        );
    }

    #[test]
    fn obelisk_home_expands_bare_tilde_and_backslash_tilde_and_normalizes_dot_segments() {
        let bare = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[("OBELISK_HOME", "~")]),
            |_| false,
        )
        .expect("bare tilde should expand");
        assert_eq!(bare.data_dir, PathBuf::from("/home/probe"));

        let backslash = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[("OBELISK_HOME", "~\\portable")]),
            |_| false,
        )
        .expect("backslash tilde should expand");
        assert_eq!(backslash.data_dir, PathBuf::from("/home/probe/portable"));

        let normalized = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[("OBELISK_HOME", "/srv/./obelisk/nested/..")]),
            |_| false,
        )
        .expect("lexical dot segments should normalize");
        assert_eq!(normalized.data_dir, PathBuf::from("/srv/obelisk"));
    }

    #[test]
    fn obelisk_home_must_resolve_to_an_absolute_path() {
        let err = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[("OBELISK_HOME", "portable/obelisk")]),
            |_| false,
        )
        .expect_err("relative OBELISK_HOME must fail");
        assert_eq!(err, ResolvePathsError::RelativeObeliskHome);
        assert!(
            err.to_string()
                .contains("OBELISK_HOME must be an absolute path or begin with ~")
        );

        let tilde_user = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[("OBELISK_HOME", "~other/obelisk")]),
            |_| false,
        )
        .expect_err("~other must not expand as current user home");
        assert_eq!(tilde_user, ResolvePathsError::RelativeObeliskHome);
    }

    #[test]
    fn blank_obelisk_home_is_treated_as_unset() {
        let env = env_from(&[
            ("OBELISK_HOME", "   "),
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "/xdg/config"),
            ("XDG_DATA_HOME", "/xdg/data"),
        ]);
        let paths = resolve_obelisk_paths(Path::new("/home/probe"), &env, |_| false)
            .expect("blank OBELISK_HOME should fall through to XDG");
        assert_eq!(paths.layout, ObeliskStorageLayout::Xdg);
    }

    #[test]
    fn existing_legacy_directory_wins_over_opt_in_xdg_paths() {
        let env = env_from(&[
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "/xdg/config"),
            ("XDG_DATA_HOME", "/xdg/data"),
        ]);
        let paths = resolve_obelisk_paths(Path::new("/home/probe"), &env, |p| {
            p == Path::new("/home/probe/.obelisk")
        })
        .expect("existing legacy dir should win");

        assert_eq!(paths.layout, ObeliskStorageLayout::Legacy);
        assert_eq!(paths.layout.as_str(), "legacy");
        assert_eq!(paths.config_dir, PathBuf::from("/home/probe/.obelisk"));
        assert_eq!(paths.data_dir, PathBuf::from("/home/probe/.obelisk"));
    }

    #[test]
    fn obelisk_use_xdg_splits_settings_from_index_data() {
        let env = env_from(&[
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "/xdg/config"),
            ("XDG_DATA_HOME", "/xdg/data"),
        ]);
        let paths = resolve_obelisk_paths(Path::new("/home/probe"), &env, |_| false)
            .expect("XDG layout should resolve");

        assert_eq!(paths.layout, ObeliskStorageLayout::Xdg);
        assert_eq!(paths.layout.as_str(), "xdg");
        assert_eq!(paths.config_dir, PathBuf::from("/xdg/config/obelisk"));
        assert_eq!(paths.data_dir, PathBuf::from("/xdg/data/obelisk"));
        assert_eq!(
            paths.settings_path,
            PathBuf::from("/xdg/config/obelisk/settings.json")
        );
        assert_eq!(
            paths.db_path,
            PathBuf::from("/xdg/data/obelisk/obelisk.sqlite")
        );
        assert_eq!(
            paths.writer_lock_path,
            PathBuf::from("/xdg/data/obelisk/writer.lock.sqlite")
        );
        assert_eq!(paths.recap_dir, PathBuf::from("/xdg/data/obelisk/recap"));
    }

    #[test]
    fn missing_relative_or_tilde_xdg_directories_fall_back_to_per_user_defaults() {
        let env = env_from(&[
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "relative/config"),
            ("XDG_DATA_HOME", ""),
        ]);
        let paths = resolve_obelisk_paths(Path::new("/home/probe"), &env, |_| false)
            .expect("invalid XDG dirs should fall back");

        assert_eq!(paths.config_dir, PathBuf::from("/home/probe/.config/obelisk"));
        assert_eq!(
            paths.data_dir,
            PathBuf::from("/home/probe/.local/share/obelisk")
        );

        let tilde_xdg = env_from(&[
            ("OBELISK_USE_XDG", "1"),
            ("XDG_CONFIG_HOME", "~/custom-config"),
            ("XDG_DATA_HOME", "~/custom-data"),
        ]);
        let tilde_paths = resolve_obelisk_paths(Path::new("/home/probe"), &tilde_xdg, |_| false)
            .expect("tilde XDG dirs do not expand ~ and should fall back");
        assert_eq!(
            tilde_paths.config_dir,
            PathBuf::from("/home/probe/.config/obelisk")
        );
        assert_eq!(
            tilde_paths.data_dir,
            PathBuf::from("/home/probe/.local/share/obelisk")
        );
    }

    #[test]
    fn xdg_is_opt_in_and_other_flag_values_keep_legacy_default() {
        let paths = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[("OBELISK_USE_XDG", "true")]),
            |_| false,
        )
        .expect("OBELISK_USE_XDG=true must remain legacy");

        assert_eq!(paths.layout, ObeliskStorageLayout::Legacy);
        assert_eq!(paths.config_dir, PathBuf::from("/home/probe/.obelisk"));
        assert_eq!(paths.data_dir, PathBuf::from("/home/probe/.obelisk"));
    }

    #[test]
    fn legacy_storage_warning_reports_advanced_configuration_documentation() {
        let paths = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[("OBELISK_HOME", "/portable/obelisk")]),
            |p| p == Path::new("/home/probe/.claude/obelisk.sqlite"),
        )
        .expect("should resolve custom layout");

        let warning = warn_legacy_storage_ignored(&paths, |p| p == paths.legacy_db_path)
            .expect("should emit warning when legacy Claude DB exists");
        assert_eq!(
            warning,
            "Obelisk legacy database at /home/probe/.claude/obelisk.sqlite was not copied to the selected layout. Move it manually if needed; see https://github.com/tommy0103/obelisk#advanced-configuration"
        );
    }

    #[test]
    fn existing_legacy_directory_alone_or_legacy_layout_or_same_db_does_not_warn() {
        let custom_paths = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[("OBELISK_HOME", "/portable/obelisk")]),
            |_| false,
        )
        .expect("should resolve custom layout");
        assert_eq!(
            warn_legacy_storage_ignored(&custom_paths, |p| p == custom_paths.legacy_dir),
            None
        );

        let legacy_paths =
            resolve_obelisk_paths(Path::new("/home/probe"), &HashMap::new(), |_| false)
                .expect("should resolve legacy layout");
        assert_eq!(warn_legacy_storage_ignored(&legacy_paths, |_| true), None);

        let same_db_paths = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[("OBELISK_HOME", "/home/probe/.claude")]),
            |_| false,
        )
        .expect("should resolve custom layout pointing at .claude");
        assert_eq!(warn_legacy_storage_ignored(&same_db_paths, |_| true), None);
    }

    #[test]
    fn storage_environment_paths_preserve_whitespace_in_actual_directory_names() {
        let paths = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[("OBELISK_HOME", "/portable/obelisk ")]),
            |_| false,
        )
        .expect("trailing space in OBELISK_HOME must be preserved");
        assert_eq!(paths.data_dir, PathBuf::from("/portable/obelisk "));

        let xdg = resolve_obelisk_paths(
            Path::new("/home/probe"),
            &env_from(&[
                ("OBELISK_USE_XDG", "1"),
                ("XDG_CONFIG_HOME", "/xdg/config "),
                ("XDG_DATA_HOME", "/xdg/data "),
            ]),
            |_| false,
        )
        .expect("trailing space in XDG dirs must be preserved");
        assert_eq!(xdg.config_dir, PathBuf::from("/xdg/config /obelisk"));
        assert_eq!(xdg.data_dir, PathBuf::from("/xdg/data /obelisk"));
    }
}
