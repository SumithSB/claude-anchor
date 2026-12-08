//! Installs the `anchor` binary, the editor wrapper and the shell hook line (bash/zsh rc, PowerShell profile).

use crate::paths::Paths;
#[cfg(windows)]
use crate::winenv;
use std::path::{Path, PathBuf};

pub const MARK: &str = "# claude-anchor";
const SH_LINE: &str = r#"[ -x "$HOME/.claude-anchor/bin/anchor" ] && claude() { "$HOME/.claude-anchor/bin/anchor" exec -- claude "$@"; }  # claude-anchor"#;
const PS_LINE: &str = r#"if (Test-Path "$HOME\.claude-anchor\bin\anchor.exe") { function claude { & "$HOME\.claude-anchor\bin\anchor.exe" exec -- claude @args } }  # claude-anchor"#;

const FISH_LINE: &str = r#"if test -x "$HOME/.claude-anchor/bin/anchor"; function claude; "$HOME/.claude-anchor/bin/anchor" exec -- claude $argv; end; end  # claude-anchor"#;
/// Old cmd.exe hook, a doskey macro in the AutoRun registry value. No longer added; our segment is matched exactly to remove it.
const CMD_SEG: &str = r#"doskey claude="%USERPROFILE%\.claude-anchor\bin\anchor.exe" exec -- claude $* 2>nul"#;

type Files = Vec<(PathBuf, &'static str, bool)>; // (file, line to add, create when missing)

/// What an install or uninstall did. `warnings` affect routing; `notes` are profile files left alone (optional).
#[derive(Default)]
pub struct Report { pub changed: Vec<PathBuf>, pub warnings: Vec<String>, pub notes: Vec<String> }

/// `<dst>.old-<n>` that doesn't exist yet. A running exe can be renamed but not overwritten, and an earlier `.old` may still be running.
fn old_name(dst: &Path) -> PathBuf {
    (0..).map(|n| { let mut s = dst.as_os_str().to_owned(); s.push(format!(".old-{n}")); PathBuf::from(s) }).find(|p| !p.exists()).expect("endless range")
}

/// Best-effort removal of earlier `.old*` copies of `dst`; ones still running stay until next time.
fn clean_old(dst: &Path) {
    let (Some(dir), Some(name)) = (dst.parent(), dst.file_name().map(|n| n.to_string_lossy().into_owned())) else { return };
    for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        if e.file_name().to_string_lossy().strip_prefix(name.as_str()).is_some_and(|r| r.starts_with(".old")) { let _ = std::fs::remove_file(e.path()); }
    }
}

/// Copies `src` to `dst` unless identical. A running exe can't be overwritten on Windows: move it aside first.
fn place(src: &Path, dst: &Path) -> std::io::Result<()> {
    let new = std::fs::read(src)?;
    if std::fs::read(dst).is_ok_and(|d| d == new) { clean_old(dst); return Ok(()); }
    clean_old(dst);
    if std::fs::write(dst, &new).is_err() {
        std::fs::rename(dst, old_name(dst))?;
        std::fs::write(dst, &new)?;
    }
    clean_old(dst);
    #[cfg(unix)]
    { use std::os::unix::fs::PermissionsExt; std::fs::set_permissions(dst, std::fs::Permissions::from_mode(0o755))?; }
    Ok(())
}

/// Copies the `anchor` binary at `src` (the CLI itself, or the tray's sidecar) to `<anchor>/bin/anchor[.exe]` and
/// `<anchor>/bin/claude-wrapper[.exe]`, plus `<anchor>/shim/claude.exe` on Windows, only when content differs.
pub fn install_binaries(paths: &Paths, src: &Path) -> Result<(), String> {
    let ext = if cfg!(windows) { ".exe" } else { "" };
    let mut dsts = vec![paths.bin().join(format!("anchor{ext}")), paths.bin().join(format!("claude-wrapper{ext}"))];
    if cfg!(windows) { dsts.push(paths.shim().join("claude.exe")); }
    for dst in dsts {
        let dir = dst.parent().unwrap_or(Path::new("."));
        crate::fsx::ensure_dir(dir).map_err(|e| format!("Couldn't create {}: {}.", dir.display(), crate::fsx::reason(&e)))?;
        place(src, &dst).map_err(|e| format!("Couldn't install {}: {}.", dst.display(), crate::fsx::reason(&e)))?;
    }
    Ok(())
}

/// AutoRun value without our segment (and its joining ` & `); None when it wasn't there. Empty string = delete the value.
pub fn strip_autorun(existing: &str) -> Option<String> {
    if !existing.contains(CMD_SEG) { return None; }
    let s = existing.replace(&format!(" & {CMD_SEG}"), "").replace(&format!("{CMD_SEG} & "), "").replace(CMD_SEG, "");
    Some(s.trim().to_string())
}

/// Does the effective execution policy of this PowerShell let a profile script run? None: not installed or unclear.
#[cfg(windows)]
fn ps_allows_scripts(exe: &str) -> Option<bool> {
    use std::os::windows::process::CommandExt;
    let o = std::process::Command::new(exe).args(["-NoProfile", "-NonInteractive", "-Command", "Get-ExecutionPolicy"])
        .env_remove("PSModulePath") // set by PowerShell 7, it stops Windows PowerShell finding Get-ExecutionPolicy
        .stdin(std::process::Stdio::null()).creation_flags(0x0800_0000).output().ok().filter(|o| o.status.success())?;
    match String::from_utf8_lossy(&o.stdout).trim().to_lowercase().as_str() {
        "restricted" | "allsigned" => Some(false),
        "remotesigned" | "unrestricted" | "bypass" => Some(true),
        _ => None,
    }
}

/// (profiles to add the line to, profiles to take it out of). Under Restricted or AllSigned PowerShell prints an error at
/// every start for a profile it can't run, so the line goes; the PATH shim routes `claude` without it.
#[cfg(windows)]
fn by_policy(files: Files) -> (Files, Files) {
    let (mut keep, mut drop) = (vec![], vec![]);
    for f in files {
        let exe = if f.0.parent().and_then(Path::file_name).is_some_and(|n| n == "PowerShell") { "pwsh" } else { "powershell" };
        match ps_allows_scripts(exe) { Some(true) => keep.push(f), Some(false) => drop.push(f), None => {} }
    }
    (keep, drop)
}

fn hook_files(home: &Path, docs: Option<&Path>, windows: bool, xdg: Option<&Path>) -> Files {
    if windows {
        let d = docs.unwrap_or(home);
        return ["PowerShell", "WindowsPowerShell"].iter()
            .map(|p| (d.join(p).join("Microsoft.PowerShell_profile.ps1"), PS_LINE, true)).collect();
    }
    let (bash, zsh) = (home.join(".bashrc"), home.join(".zshrc"));
    let none = !bash.exists() && !zsh.exists();
    let fish = xdg.map_or_else(|| home.join(".config"), Path::to_path_buf).join("fish");
    let has_fish = fish.is_dir();
    vec![(bash, SH_LINE, none), (zsh, SH_LINE, false), (fish.join("conf.d/claude-anchor.fish"), FISH_LINE, has_fish)]
}

fn files(paths: &Paths) -> Files {
    let xdg = std::env::var_os("XDG_CONFIG_HOME").filter(|v| !v.is_empty()).map(PathBuf::from);
    hook_files(&paths.home, dirs::document_dir().as_deref(), cfg!(windows), xdg.as_deref())
}

/// Adds the hook line to each file. Files that can't be read as UTF-8 or written (OneDrive, Controlled Folder Access) become notes.
fn add(files: Files) -> (Vec<PathBuf>, Vec<String>) {
    let (mut changed, mut notes) = (vec![], vec![]);
    for (f, line, create) in files {
        let text = match std::fs::read_to_string(&f) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound && create => String::new(),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            Err(e) => { notes.push(format!("Left {} alone: {}.", f.display(), crate::fsx::reason(&e))); continue; }
        };
        if text.lines().any(|l| l.contains(MARK)) { continue; }
        let nl = if text.contains("\r\n") { "\r\n" } else { "\n" };
        let sep = if text.is_empty() || text.ends_with('\n') { "" } else { nl };
        let out = format!("{text}{sep}{line}{nl}");
        let write = || -> std::io::Result<()> {
            if let Some(d) = f.parent() { std::fs::create_dir_all(d)?; }
            std::fs::write(&f, out)
        };
        match write() {
            Ok(()) => changed.push(f),
            Err(e) => notes.push(format!("Couldn't update {}: {}.", f.display(), crate::fsx::reason(&e))),
        }
    }
    (changed, notes)
}

/// Removes our line; a fish or PowerShell file that held only that line is deleted.
fn remove(files: Files) -> (Vec<PathBuf>, Vec<String>) {
    let (mut changed, mut notes) = (vec![], vec![]);
    for (f, _, _) in files {
        let text = match std::fs::read_to_string(&f) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            Err(e) => { notes.push(format!("Left {} alone: {}.", f.display(), crate::fsx::reason(&e))); continue; }
        };
        let out: String = text.split_inclusive('\n').filter(|l| !l.contains(MARK)).collect();
        if out == text { continue; }
        let ours = out.trim().is_empty() && f.extension().is_some_and(|e| e == "fish" || e == "ps1");
        match if ours { std::fs::remove_file(&f) } else { std::fs::write(&f, out) } {
            Ok(()) => changed.push(f),
            Err(e) => notes.push(format!("Couldn't update {}: {}.", f.display(), crate::fsx::reason(&e))),
        }
    }
    (changed, notes)
}

#[cfg(windows)]
const AUTORUN_PATH: &str = r"HKCU\Software\Microsoft\Command Processor\AutoRun";

#[cfg(windows)]
fn drop_autorun(r: &mut Report) {
    match winenv::autorun_edit(|c| c.and_then(strip_autorun)) {
        Ok(true) => r.changed.push(AUTORUN_PATH.into()),
        Ok(false) => {}
        Err(e) => r.warnings.push(format!("Couldn't remove the old cmd.exe hook: {e}.")),
    }
}

/// Windows routing: drops the old AutoRun macro and puts the shim folder first on the user PATH.
#[cfg(windows)]
fn windows_install(paths: &Paths, r: &mut Report) {
    drop_autorun(r);
    let shim = paths.shim();
    if !shim.join("claude.exe").is_file() { return; }
    match shim.to_str().ok_or_else(|| "The shim folder has a name PATH can't hold.".to_string()).and_then(winenv::user_path_prepend) {
        Ok(true) => r.changed.push(r"HKCU\Environment\Path".into()),
        Ok(false) => {}
        Err(e) => r.warnings.push(format!("{e} Add {} to your PATH by hand, first in the list.", shim.display())),
    }
}

#[cfg(windows)]
fn windows_uninstall(paths: &Paths, r: &mut Report) {
    drop_autorun(r);
    let (dir, exe) = (paths.shim(), paths.shim().join("claude.exe"));
    match dir.to_str().ok_or_else(|| "The shim folder has a name PATH can't hold.".to_string()).and_then(winenv::user_path_remove) {
        Ok(true) => r.changed.push(r"HKCU\Environment\Path".into()),
        Ok(false) => {}
        Err(e) => r.warnings.push(e),
    }
    if exe.exists() {
        // A running `claude` holds the file: renaming frees the name, and the leftover can go once it exits.
        if std::fs::remove_file(&exe).is_ok() { r.changed.push(exe.clone()); }
        else if std::fs::rename(&exe, old_name(&exe)).is_ok() { r.changed.push(exe.clone()); r.warnings.push(format!("A running claude still uses the shim. Delete {} after it exits.", dir.display())); }
        else { r.warnings.push(format!("Couldn't remove {}. Delete it yourself after closing Claude Code.", exe.display())); }
    }
    clean_old(&exe);
    let _ = std::fs::remove_dir(&dir);
}

/// Windows: the shim and PATH entry, the old AutoRun macro removed, profile lines only where PowerShell can run them.
/// Elsewhere: the hook line in every rc file.
pub fn install_hook(paths: &Paths) -> Result<Report, String> {
    if cfg!(target_os = "macos") { return Err("On macOS the Claude Anchor app installs its own shell hook.".into()); }
    #[cfg(windows)]
    let (keep, drop) = by_policy(files(paths));
    #[cfg(not(windows))]
    let (keep, drop): (Files, Files) = (files(paths), vec![]);
    let mut r = Report::default();
    (r.changed, r.notes) = add(keep);
    let (c, n) = remove(drop);
    r.changed.extend(c);
    r.notes.extend(n);
    #[cfg(windows)]
    windows_install(paths, &mut r);
    Ok(r)
}

/// Removes everything `install_hook` added (and the shim on Windows).
pub fn uninstall_hook(paths: &Paths) -> Result<Report, String> {
    if cfg!(target_os = "macos") { return Ok(Report::default()); } // the Swift app owns ~/.zshrc there
    let mut r = Report::default();
    (r.changed, r.notes) = remove(files(paths));
    #[cfg(windows)]
    windows_uninstall(paths, &mut r);
    Ok(r)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn add_is_idempotent_and_remove_keeps_the_rest() {
        let t = tempfile::tempdir().unwrap();
        let zsh = t.path().join(".zshrc");
        std::fs::write(&zsh, "alias a=b\r\nexport X=1").unwrap();
        let go = || hook_files(t.path(), None, false, None);
        assert_eq!(add(go()).0, vec![zsh.clone()]);
        let once = std::fs::read_to_string(&zsh).unwrap();
        assert_eq!(once, format!("alias a=b\r\nexport X=1\r\n{SH_LINE}\r\n"));
        assert!(add(go()).0.is_empty());
        assert_eq!(std::fs::read_to_string(&zsh).unwrap(), once);
        assert!(!t.path().join(".bashrc").exists(), "bashrc only created when neither rc exists");
        assert_eq!(remove(go()).0, vec![zsh.clone()]);
        assert_eq!(std::fs::read_to_string(&zsh).unwrap(), "alias a=b\r\nexport X=1\r\n");
        assert!(remove(go()).0.is_empty());
    }

    #[test]
    fn creates_bashrc_or_powershell_profiles() {
        let t = tempfile::tempdir().unwrap();
        assert_eq!(add(hook_files(t.path(), None, false, None)).0, vec![t.path().join(".bashrc")]);
        let d = tempfile::tempdir().unwrap();
        let got = add(hook_files(t.path(), Some(d.path()), true, None)).0;
        assert_eq!(got.len(), 2);
        assert!(std::fs::read_to_string(&got[0]).unwrap().contains("anchor.exe"));
    }

    #[test]
    fn profiles_we_cant_read_are_notes_and_a_profile_with_only_our_line_goes() {
        let d = tempfile::tempdir().unwrap();
        let files = || hook_files(d.path(), Some(d.path()), true, None);
        let (ours, utf16) = (files()[0].0.clone(), files()[1].0.clone());
        std::fs::create_dir_all(utf16.parent().unwrap()).unwrap();
        let wide: Vec<u8> = [0xFF, 0xFE].into_iter().chain("Write-Host hi\r\n".encode_utf16().flat_map(u16::to_le_bytes)).collect();
        std::fs::write(&utf16, &wide).unwrap();
        let (changed, notes) = add(files());
        assert_eq!(changed, vec![ours.clone()]);
        assert_eq!(notes.len(), 1);
        assert!(notes[0].starts_with("Left ") && notes[0].contains("valid UTF-8"), "{notes:?}");
        assert_eq!(std::fs::read(&utf16).unwrap(), wide, "left byte for byte");
        let (changed, notes) = remove(files());
        assert_eq!(changed, vec![ours.clone()]);
        assert!(!ours.exists() && notes.len() == 1);
        std::fs::write(&ours, "Write-Host hi\n").unwrap();
        add(files());
        assert_eq!(remove(files()).0, vec![ours.clone()]);
        assert_eq!(std::fs::read_to_string(&ours).unwrap(), "Write-Host hi\n", "other lines stay");
    }

    #[test]
    fn fish_hook_only_when_fish_dir_exists_and_file_is_deleted_on_remove() {
        let t = tempfile::tempdir().unwrap();
        let f = t.path().join(".config/fish/conf.d/claude-anchor.fish");
        assert!(!add(hook_files(t.path(), None, false, None)).0.contains(&f));
        std::fs::create_dir_all(t.path().join(".config/fish")).unwrap();
        assert!(add(hook_files(t.path(), None, false, None)).0.contains(&f));
        assert_eq!(std::fs::read_to_string(&f).unwrap(), format!("{FISH_LINE}\n"));
        assert!(remove(hook_files(t.path(), None, false, None)).0.contains(&f));
        assert!(!f.exists());
        let x = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(x.path().join("fish")).unwrap();
        assert!(add(hook_files(t.path(), None, false, Some(x.path()))).0.contains(&x.path().join("fish/conf.d/claude-anchor.fish")));
    }

    #[test]
    fn autorun_strip_removes_only_our_segment() {
        let m = format!("echo hi & {CMD_SEG}");
        assert_eq!(strip_autorun(&m).as_deref(), Some("echo hi"));
        assert_eq!(strip_autorun(CMD_SEG).as_deref(), Some(""));
        assert_eq!(strip_autorun(&format!("{CMD_SEG} & echo hi")).as_deref(), Some("echo hi"));
        assert_eq!(strip_autorun("echo hi"), None);
    }

    #[test]
    fn binaries_copy_once_and_replace_changes() {
        let t = tempfile::tempdir().unwrap();
        let paths = Paths::from_home(t.path());
        let src = t.path().join("src");
        std::fs::write(&src, b"v1").unwrap();
        install_binaries(&paths, &src).unwrap();
        std::fs::write(&src, b"v2").unwrap();
        install_binaries(&paths, &src).unwrap();
        let ext = if cfg!(windows) { ".exe" } else { "" };
        assert_eq!(std::fs::read(paths.bin().join(format!("claude-wrapper{ext}"))).unwrap(), b"v2");
        assert_eq!(paths.shim().join("claude.exe").exists(), cfg!(windows));
    }

    #[test]
    fn old_copies_get_unique_names_and_are_cleaned_up() {
        let t = tempfile::tempdir().unwrap();
        let dst = t.path().join("anchor.exe");
        assert_eq!(old_name(&dst), t.path().join("anchor.exe.old-0"));
        std::fs::write(t.path().join("anchor.exe.old-0"), "running").unwrap();
        std::fs::write(t.path().join("anchor.exe.old-1"), "running").unwrap();
        std::fs::write(t.path().join("anchor.exe.old"), "legacy").unwrap();
        std::fs::write(t.path().join("other.exe.old-0"), "keep").unwrap();
        assert_eq!(old_name(&dst), t.path().join("anchor.exe.old-2"));
        let src = t.path().join("src");
        std::fs::write(&src, b"new").unwrap();
        place(&src, &dst).unwrap();
        assert_eq!(std::fs::read(&dst).unwrap(), b"new");
        let left: Vec<_> = std::fs::read_dir(t.path()).unwrap().flatten().map(|e| e.file_name().to_string_lossy().into_owned()).filter(|n| n.contains(".old")).collect();
        assert_eq!(left, vec!["other.exe.old-0"]);
    }
}
