//! `anchor exec -- claude …` and the editor wrapper: pick the account for the cwd, share the folder's
//! conversations, then run the program. Port of anchor.zsh `claude()` and the zsh editor wrapper.
//! On Windows the same code is the `claude.exe` PATH shim (see `run_shim`).

use crate::{accounts, paths::Paths, routes, sync};
use std::ffi::{OsStr, OsString};
use std::path::{Path, PathBuf};
use std::process::Command;

type Envs = Vec<(&'static str, Option<OsString>)>;

/// How many shim launches may nest. Claude Code running `claude` in its Bash tool nests once or twice; a loop never ends.
const MAX_SHIM_DEPTH: u32 = 8;

fn set(name: &str) -> bool { std::env::var_os(name).is_some_and(|v| !v.is_empty()) }

/// Env changes for the cwd's account; empty when routing is bypassed or nothing matches.
fn route(paths: &Paths) -> Envs {
    if set("CLAUDE_ANCHOR_OFF") || set("CLAUDE_CONFIG_DIR") { return vec![]; }
    let Ok(text) = std::fs::read_to_string(paths.routes()) else { return vec![] };
    let Ok(cwd) = std::env::current_dir() else { return vec![] };
    let Some(dir) = routes::resolve(&text, &cwd.to_string_lossy()) else { return vec![] };
    if !set("CLAUDE_ANCHOR_NO_SYNC") { sync::sync_project(&cwd, &sync::account_dirs(paths), &paths.copied()); }
    if paths.is_primary(&dir) {
        vec![("CLAUDE_CONFIG_DIR", None), ("CLAUDE_ANCHOR_ACCOUNT", Some("primary".into()))]
    } else {
        let id = std::path::Path::new(&dir).file_name().unwrap_or_default().to_os_string();
        vec![("CLAUDE_CONFIG_DIR", Some(dir.into())), ("CLAUDE_ANCHOR_ACCOUNT", Some(id))]
    }
}

/// std quotes the arguments of .cmd/.bat files itself, so no `cmd /C`.
fn command(prog: &OsStr, rest: &[OsString], envs: &Envs) -> Command {
    let mut c = Command::new(prog);
    c.args(rest);
    for (k, v) in envs { match v { Some(v) => { c.env(k, v); } None => { c.env_remove(k); } } }
    c
}

/// A bare `claude` on Windows is found by our resolver, never by CreateProcess: its PATH search would find the shim again.
fn program(paths: &Paths, prog: &OsStr) -> Option<OsString> {
    let p = Path::new(prog);
    if cfg!(windows) && p.components().count() == 1 && p.file_stem().is_some_and(|s| s.eq_ignore_ascii_case("claude")) {
        return accounts::claude_path(paths).map(PathBuf::into_os_string);
    }
    Some(prog.to_owned())
}

/// Runs `args[0]` with `args[1..]` routed for the current folder. Returns the exit code
/// (on Unix it replaces the process and only returns on failure).
pub fn run(args: Vec<OsString>) -> i32 { run_with(args, false, vec![]) }

/// `claude.exe` in the shim folder was started: same as `anchor exec -- claude <args>`.
pub fn run_shim(mut args: Vec<OsString>) -> i32 {
    let depth: u32 = std::env::var("CLAUDE_ANCHOR_SHIM_DEPTH").ok().and_then(|d| d.parse().ok()).unwrap_or(0);
    if depth >= MAX_SHIM_DEPTH {
        eprintln!("anchor: `claude` started itself {depth} times in a row. Some other `claude` on your PATH probably runs `claude` again. Remove it, or set CLAUDE_ANCHOR_OFF=1 and run `anchor uninstall`.");
        return 1;
    }
    args.insert(0, "claude".into());
    run_with(args, false, vec![("CLAUDE_ANCHOR_SHIM_DEPTH", Some((depth + 1).to_string().into()))])
}

/// `pause`: this is a window opened just for the command (sign-in), so after a failure wait for Enter before it closes.
pub fn run_with(args: Vec<OsString>, pause: bool, extra: Envs) -> i32 {
    let Some((prog, rest)) = args.split_first() else {
        eprintln!("anchor: usage: anchor exec -- <program> [args…]");
        return 2;
    };
    #[cfg(windows)]
    if pause { console_std(); }
    let paths = Paths::get();
    let mut envs = route(&paths);
    envs.extend(extra);
    let code = match program(&paths, prog) {
        Some(p) => launch(&p, rest, &envs),
        None => { eprintln!("anchor: Claude Code isn't installed. Install it, then try again."); 127 }
    };
    if pause && code != 0 {
        eprintln!("\nExited with code {code}. Press Enter to close this window.");
        let _ = std::io::stdin().read_line(&mut String::new());
    }
    code
}

/// A window made by a GUI app starts with no usable standard handles (the parent had none to pass on): use the console.
#[cfg(windows)]
fn console_std() {
    use std::os::windows::io::IntoRawHandle;
    use windows_sys::Win32::Foundation::INVALID_HANDLE_VALUE;
    use windows_sys::Win32::System::Console::{GetStdHandle, SetStdHandle, STD_ERROR_HANDLE, STD_INPUT_HANDLE, STD_OUTPUT_HANDLE};
    for (id, dev) in [(STD_INPUT_HANDLE, "CONIN$"), (STD_OUTPUT_HANDLE, "CONOUT$"), (STD_ERROR_HANDLE, "CONOUT$")] {
        let h = unsafe { GetStdHandle(id) };
        if !h.is_null() && h != INVALID_HANDLE_VALUE { continue; }
        if let Ok(f) = std::fs::OpenOptions::new().read(true).write(true).open(dev) { unsafe { SetStdHandle(id, f.into_raw_handle() as _) }; }
    }
}

#[cfg(unix)]
fn launch(prog: &OsStr, rest: &[OsString], envs: &Envs) -> i32 {
    use std::os::unix::process::CommandExt;
    let e = command(prog, rest, envs).exec();
    eprintln!("anchor: couldn't run {}: {e}", prog.to_string_lossy());
    127
}

#[cfg(windows)]
fn launch(prog: &OsStr, rest: &[OsString], envs: &Envs) -> i32 {
    let child = command(prog, rest, envs).spawn();
    // The child owns Ctrl+C; we only wait for it. Set after the spawn: a child inherits "ignore Ctrl+C".
    unsafe { windows_sys::Win32::System::Console::SetConsoleCtrlHandler(None, 1); }
    match child.and_then(|mut c| c.wait()) {
        Ok(s) => s.code().unwrap_or(1),
        Err(e) => { eprintln!("anchor: couldn't run {}: {e}", prog.to_string_lossy()); 127 }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bare_claude_resolves_only_on_windows() {
        let paths = Paths::from_home(std::env::temp_dir());
        assert_eq!(program(&paths, OsStr::new("echo")).as_deref(), Some(OsStr::new("echo")));
        assert_eq!(program(&paths, OsStr::new("/x/claude")).as_deref(), Some(OsStr::new("/x/claude")));
        if !cfg!(windows) { assert_eq!(program(&paths, OsStr::new("claude")).as_deref(), Some(OsStr::new("claude"))); }
    }

    #[test]
    fn a_shim_loop_stops_with_a_clear_message() {
        std::env::set_var("CLAUDE_ANCHOR_SHIM_DEPTH", MAX_SHIM_DEPTH.to_string());
        assert_eq!(run_shim(vec![]), 1);
        std::env::remove_var("CLAUDE_ANCHOR_SHIM_DEPTH");
    }
}
