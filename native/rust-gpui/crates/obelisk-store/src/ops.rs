// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

use std::ffi::OsStr;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Instant;

use crate::StoreError;
use crate::models::BuildTriggerResult;
use crate::paths::{ObeliskPaths, ObeliskStorageLayout};

pub fn metadata_never_index_path(data_dir: &Path) -> PathBuf {
    data_dir.join(".metadata_never_index")
}

pub fn ensure_metadata_never_index(data_dir: &Path) -> Result<PathBuf, StoreError> {
    std::fs::create_dir_all(data_dir)?;
    let marker = metadata_never_index_path(data_dir);
    match std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&marker)
    {
        Ok(_) => Ok(marker),
        Err(err) if err.kind() == ErrorKind::AlreadyExists => Ok(marker),
        Err(err) => Err(StoreError::Io(err)),
    }
}

fn has_executable_or_bundle_extension(path: &Path) -> bool {
    const UNSAFE_EXTENSIONS: &[&str] = &[
        "app", "command", "sh", "desktop", "appimage", "run", "bin", "csh", "zsh", "bash",
    ];
    path.extension()
        .and_then(|ext| ext.to_str())
        .is_some_and(|ext| {
            UNSAFE_EXTENSIONS
                .iter()
                .any(|unsafe_ext| ext.eq_ignore_ascii_case(unsafe_ext))
        })
}

pub fn build_reveal_command_for_os(os: &str, canonical_target: &Path) -> (String, Vec<String>) {
    match os {
        "macos" => (
            "open".to_string(),
            vec![
                "-R".to_string(),
                canonical_target.to_string_lossy().into_owned(),
            ],
        ),
        "windows" => (
            "explorer".to_string(),
            vec![format!("/select,{}", canonical_target.display())],
        ),
        _ => {
            // On Linux (and other freedesktop targets), `xdg-open` launches `.desktop`/executables
            // if given a file or bundle directly. Always pass the containing parent directory for
            // files and for any `.app`/`.command`/`.sh`/`.desktop` bundle or script path.
            let target_dir = if !has_executable_or_bundle_extension(canonical_target)
                && canonical_target.is_dir()
            {
                canonical_target
            } else {
                canonical_target
                    .parent()
                    .filter(|p| !p.as_os_str().is_empty())
                    .unwrap_or(canonical_target)
            };
            (
                "xdg-open".to_string(),
                vec![target_dir.to_string_lossy().into_owned()],
            )
        }
    }
}

pub fn build_reveal_command(canonical_target: &Path) -> (String, Vec<String>) {
    build_reveal_command_for_os(std::env::consts::OS, canonical_target)
}

pub fn reveal_path(target: &Path) -> Result<(), StoreError> {
    if !target.exists() {
        return Err(StoreError::Io(std::io::Error::new(
            ErrorKind::NotFound,
            format!("cannot reveal non-existent path: {}", target.display()),
        )));
    }
    let canonical = std::fs::canonicalize(target)?;
    let (program, args) = build_reveal_command(&canonical);

    let output = Command::new(&program)
        .args(&args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .output()?;

    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        let detail = if stderr.is_empty() {
            format!("exit status {}", output.status)
        } else {
            stderr
        };
        return Err(StoreError::Io(std::io::Error::other(format!(
            "`{program}` failed revealing {}: {detail}",
            canonical.display()
        ))));
    }

    Ok(())
}

fn configure_layout_env(cmd: &mut Command, paths: &ObeliskPaths) {
    match paths.layout {
        ObeliskStorageLayout::Custom => {
            cmd.env("OBELISK_HOME", &paths.data_dir);
            cmd.env_remove("OBELISK_USE_XDG");
        }
        ObeliskStorageLayout::Xdg => {
            cmd.env_remove("OBELISK_HOME");
            cmd.env("OBELISK_USE_XDG", "1");
            if let Some(xdg_config_home) = paths.config_dir.parent() {
                cmd.env("XDG_CONFIG_HOME", xdg_config_home);
            }
            if let Some(xdg_data_home) = paths.data_dir.parent() {
                cmd.env("XDG_DATA_HOME", xdg_data_home);
            }
        }
        ObeliskStorageLayout::Legacy => {
            cmd.env_remove("OBELISK_HOME");
            cmd.env_remove("OBELISK_USE_XDG");
            if let Some(home_dir) = paths.legacy_dir.parent() {
                cmd.env("HOME", home_dir);
            }
        }
    }
}

fn find_sibling_repo_cli_entry() -> Option<PathBuf> {
    let mut roots: Vec<PathBuf> = Vec::new();
    if let Ok(exe) = std::env::current_exe() {
        roots.extend(exe.ancestors().map(Path::to_path_buf));
    }
    if let Ok(cwd) = std::env::current_dir() {
        roots.extend(cwd.ancestors().map(Path::to_path_buf));
    }

    for root in roots {
        let dist_entry = root
            .join("packages")
            .join("cli")
            .join("dist")
            .join("cli")
            .join("src")
            .join("obelisk.js");
        if dist_entry.is_file() {
            return Some(dist_entry);
        }
    }
    None
}

fn run_build_candidate(
    program: &OsStr,
    args: &[&OsStr],
    paths: &ObeliskPaths,
    path_override: Option<&OsStr>,
) -> std::io::Result<std::process::Output> {
    let mut cmd = Command::new(program);
    cmd.args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    configure_layout_env(&mut cmd, paths);
    if let Some(path_val) = path_override {
        cmd.env("PATH", path_val);
    }
    cmd.output()
}

fn output_to_build_result(
    command_label: String,
    output: std::process::Output,
    started: Instant,
) -> BuildTriggerResult {
    BuildTriggerResult {
        command: command_label,
        exit_code: output.status.code(),
        stdout: String::from_utf8_lossy(&output.stdout).into_owned(),
        stderr: String::from_utf8_lossy(&output.stderr).into_owned(),
        duration_ms: started.elapsed().as_millis(),
        succeeded: output.status.success(),
    }
}

fn trigger_obelisk_build_internal(
    paths: &ObeliskPaths,
    path_override: Option<&OsStr>,
    allow_sibling_lookup: bool,
) -> BuildTriggerResult {
    let started = Instant::now();

    match run_build_candidate(
        OsStr::new("obelisk"),
        &[OsStr::new("--build")],
        paths,
        path_override,
    ) {
        Ok(output) => {
            return output_to_build_result("obelisk --build".into(), output, started);
        }
        Err(err) if err.kind() != ErrorKind::NotFound => {
            return BuildTriggerResult {
                command: "obelisk --build".into(),
                exit_code: None,
                stdout: String::new(),
                stderr: format!("Failed to launch `obelisk --build`: {err}"),
                duration_ms: started.elapsed().as_millis(),
                succeeded: false,
            };
        }
        Err(_) => {}
    }

    if allow_sibling_lookup
        && let Some(cli_js) = find_sibling_repo_cli_entry()
    {
        let label = format!("node {} --build", cli_js.display());
        match run_build_candidate(
            OsStr::new("node"),
            &[cli_js.as_os_str(), OsStr::new("--build")],
            paths,
            path_override,
        ) {
            Ok(output) => {
                return output_to_build_result(label, output, started);
            }
            Err(err) if err.kind() != ErrorKind::NotFound => {
                return BuildTriggerResult {
                    command: label,
                    exit_code: None,
                    stdout: String::new(),
                    stderr: format!("Failed to launch sibling CLI `{}`: {err}", cli_js.display()),
                    duration_ms: started.elapsed().as_millis(),
                    succeeded: false,
                };
            }
            Err(_) => {}
        }
    }

    let npx_label = "npx --no-install obelisk --build".to_string();
    match run_build_candidate(
        OsStr::new("npx"),
        &[
            OsStr::new("--no-install"),
            OsStr::new("obelisk"),
            OsStr::new("--build"),
        ],
        paths,
        path_override,
    ) {
        Ok(output) if output.status.success() => {
            output_to_build_result(npx_label, output, started)
        }
        Ok(output) => {
            let raw_stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
            let guidance = "`obelisk` CLI was not found on PATH; install `@obelisk-apps/cli` (e.g. `npm install -g @obelisk-apps/cli`) and ensure `obelisk` is on PATH.";
            let stderr = if raw_stderr.is_empty() {
                guidance.to_string()
            } else {
                format!("{guidance}\n{raw_stderr}")
            };
            BuildTriggerResult {
                command: npx_label,
                exit_code: output.status.code(),
                stdout: String::from_utf8_lossy(&output.stdout).into_owned(),
                stderr,
                duration_ms: started.elapsed().as_millis(),
                succeeded: false,
            }
        }
        Err(_) => BuildTriggerResult {
            command: "obelisk --build".into(),
            exit_code: None,
            stdout: String::new(),
            stderr: "`obelisk` CLI was not found on PATH; install `@obelisk-apps/cli` (e.g. `npm install -g @obelisk-apps/cli`) and ensure `obelisk` is on PATH.".into(),
            duration_ms: started.elapsed().as_millis(),
            succeeded: false,
        },
    }
}

pub fn trigger_obelisk_build(paths: &ObeliskPaths) -> BuildTriggerResult {
    trigger_obelisk_build_internal(paths, None, true)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_paths(root: &Path, layout: ObeliskStorageLayout) -> ObeliskPaths {
        let data_dir = match layout {
            ObeliskStorageLayout::Custom => root.join("custom-obelisk"),
            ObeliskStorageLayout::Xdg => root.join(".local/share/obelisk"),
            ObeliskStorageLayout::Legacy => root.join(".obelisk"),
        };
        let config_dir = match layout {
            ObeliskStorageLayout::Custom => data_dir.clone(),
            ObeliskStorageLayout::Xdg => root.join(".config/obelisk"),
            ObeliskStorageLayout::Legacy => data_dir.clone(),
        };
        ObeliskPaths {
            layout,
            settings_path: config_dir.join("settings.json"),
            db_path: data_dir.join("obelisk.sqlite"),
            writer_lock_path: data_dir.join("writer.lock.sqlite"),
            recap_dir: data_dir.join("recap"),
            config_dir,
            data_dir,
            legacy_dir: root.join(".obelisk"),
            legacy_db_path: root.join(".claude/obelisk.sqlite"),
        }
    }

    #[test]
    fn ensure_metadata_never_index_creates_marker_and_is_idempotent() {
        let temp = tempfile::tempdir().expect("tempdir");
        let data_dir = temp.path().join("nested").join("obelisk-data");

        let expected = metadata_never_index_path(&data_dir);
        assert!(!expected.exists());

        let created = ensure_metadata_never_index(&data_dir).expect("create marker");
        assert_eq!(created, expected);
        assert!(created.is_file());

        // Write sentinel bytes to verify subsequent calls are idempotent and do not truncate/fail.
        std::fs::write(&created, b"keep").expect("write sentinel");
        let second = ensure_metadata_never_index(&data_dir).expect("idempotent second call");
        assert_eq!(second, expected);
        assert_eq!(std::fs::read(&second).expect("read sentinel"), b"keep");
    }

    #[test]
    fn build_reveal_command_for_os_never_executes_app_command_or_sh_targets() {
        let temp = tempfile::tempdir().expect("tempdir");
        let app_bundle = temp.path().join("Malicious.app");
        std::fs::create_dir_all(&app_bundle).expect("create .app bundle dir");
        let sh_script = temp.path().join("exploit.sh");
        std::fs::write(&sh_script, b"#!/bin/sh\necho pwn\n").expect("create .sh");
        let cmd_script = temp.path().join("autorun.command");
        std::fs::write(&cmd_script, b"#!/bin/sh\necho pwn\n").expect("create .command");
        let safe_dir = temp.path().join("sessions");
        std::fs::create_dir_all(&safe_dir).expect("create safe dir");

        for dangerous in [&app_bundle, &sh_script, &cmd_script] {
            let (mac_prog, mac_args) = build_reveal_command_for_os("macos", dangerous);
            assert_eq!(mac_prog, "open");
            assert_eq!(
                mac_args,
                vec!["-R".to_string(), dangerous.to_string_lossy().into_owned()],
                "macOS must pass -R so Finder reveals rather than launches {:?}",
                dangerous
            );

            let (linux_prog, linux_args) = build_reveal_command_for_os("linux", dangerous);
            assert_eq!(linux_prog, "xdg-open");
            assert_eq!(
                linux_args,
                vec![temp.path().to_string_lossy().into_owned()],
                "Linux must pass containing parent folder, never {:?} itself",
                dangerous
            );
        }

        // Normal directory reveals itself on Linux and uses -R on macOS.
        let (linux_dir_prog, linux_dir_args) = build_reveal_command_for_os("linux", &safe_dir);
        assert_eq!(linux_dir_prog, "xdg-open");
        assert_eq!(
            linux_dir_args,
            vec![safe_dir.to_string_lossy().into_owned()]
        );

        // Missing target must fail with NotFound before invoking any external command.
        let missing = temp.path().join("does-not-exist.jsonl");
        let err = reveal_path(&missing).expect_err("missing path must error");
        match err {
            StoreError::Io(io_err) => assert_eq!(io_err.kind(), ErrorKind::NotFound),
            other => panic!("expected StoreError::Io(NotFound), got {other:?}"),
        }
    }

    #[test]
    fn trigger_obelisk_build_propagates_layout_env_and_handles_missing_cli_gracefully() {
        let temp = tempfile::tempdir().expect("tempdir");
        let empty_bin = temp.path().join("empty-bin");
        std::fs::create_dir_all(&empty_bin).expect("create empty bin");

        let custom_paths = sample_paths(temp.path(), ObeliskStorageLayout::Custom);
        let missing_res =
            trigger_obelisk_build_internal(&custom_paths, Some(empty_bin.as_os_str()), false);
        assert!(!missing_res.succeeded);
        assert!(
            missing_res.stderr.contains("obelisk") && missing_res.stderr.contains("PATH"),
            "expected actionable stderr when CLI is missing, got: {}",
            missing_res.stderr
        );

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;

            let bin_dir = temp.path().join("mock-bin");
            std::fs::create_dir_all(&bin_dir).expect("create mock bin");
            let mock_obelisk = bin_dir.join("obelisk");
            std::fs::write(
                &mock_obelisk,
                "#!/bin/sh\nprintf 'ARGS=%s|HOME=%s|XDG=%s' \"$*\" \"${OBELISK_HOME:-}\" \"${OBELISK_USE_XDG:-}\"\n",
            )
            .expect("write mock obelisk");
            let mut perms = std::fs::metadata(&mock_obelisk)
                .expect("stat mock")
                .permissions();
            perms.set_mode(0o755);
            std::fs::set_permissions(&mock_obelisk, perms).expect("chmod +x");

            let path_env = format!("{}:/bin:/usr/bin", bin_dir.display());

            let custom_res = trigger_obelisk_build_internal(
                &custom_paths,
                Some(OsStr::new(&path_env)),
                false,
            );
            assert!(custom_res.succeeded, "stderr: {}", custom_res.stderr);
            assert_eq!(
                custom_res.stdout,
                format!("ARGS=--build|HOME={}|XDG=", custom_paths.data_dir.display())
            );

            let xdg_paths = sample_paths(temp.path(), ObeliskStorageLayout::Xdg);
            let xdg_res =
                trigger_obelisk_build_internal(&xdg_paths, Some(OsStr::new(&path_env)), false);
            assert!(xdg_res.succeeded, "stderr: {}", xdg_res.stderr);
            assert_eq!(xdg_res.stdout, "ARGS=--build|HOME=|XDG=1");
        }
    }
}
