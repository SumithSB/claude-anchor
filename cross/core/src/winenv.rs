//! Windows user environment: the shim folder on the user PATH. The edit helpers are pure (tested on every OS);
//! the registry access is raw API so the value keeps its type (REG_EXPAND_SZ), unexpanded %VARS% and non-ASCII paths.

/// PATH entries match ignoring case and a trailing slash.
fn same_entry(a: &str, b: &str) -> bool {
    let n = |s: &str| s.trim().trim_end_matches(['\\', '/']).to_lowercase();
    n(a) == n(b)
}

/// PATH with `dir` first (other entries untouched, byte for byte). Same as `existing` when it already is.
pub fn path_prepend(existing: Option<&str>, dir: &str) -> String {
    let rest = existing.unwrap_or("");
    std::iter::once(dir).chain(rest.split(';').filter(|e| !rest.is_empty() && !same_entry(e, dir))).collect::<Vec<_>>().join(";")
}

/// PATH without `dir`; None when it wasn't there. Empty result = delete the value.
pub fn path_remove(existing: &str, dir: &str) -> Option<String> {
    if !existing.split(';').any(|e| same_entry(e, dir)) { return None; }
    Some(existing.split(';').filter(|e| !same_entry(e, dir)).collect::<Vec<_>>().join(";"))
}

#[cfg(windows)]
mod reg {
    use windows_sys::Win32::Foundation::{ERROR_FILE_NOT_FOUND, ERROR_MORE_DATA, ERROR_SUCCESS};
    use windows_sys::Win32::System::Registry::*;

    pub const SZ: u32 = REG_SZ;
    pub const EXPAND_SZ: u32 = REG_EXPAND_SZ;

    fn wide(s: &str) -> Vec<u16> { s.encode_utf16().chain(Some(0)).collect() }
    fn err(what: &str, code: u32) -> String { format!("{what} (Windows error {code})") }

    /// Opens a key under HKEY_CURRENT_USER; Ok(None) when it doesn't exist.
    fn open(sub: &str, access: u32) -> Result<Option<HKEY>, String> {
        let mut h: HKEY = std::ptr::null_mut();
        match unsafe { RegOpenKeyExW(HKEY_CURRENT_USER, wide(sub).as_ptr(), 0, access, &mut h) } {
            ERROR_SUCCESS => Ok(Some(h)),
            ERROR_FILE_NOT_FOUND => Ok(None),
            c => Err(err(&format!("Couldn't open HKCU\\{sub}"), c)),
        }
    }

    /// (type, raw text) of a REG_SZ / REG_EXPAND_SZ value; Ok(None) when the key or value doesn't exist.
    pub fn get(sub: &str, name: &str) -> Result<Option<(u32, String)>, String> {
        let Some(h) = open(sub, KEY_QUERY_VALUE)? else { return Ok(None) };
        let n = wide(name);
        let (mut ty, mut bytes) = (0u32, 0u32);
        let mut code = unsafe { RegQueryValueExW(h, n.as_ptr(), std::ptr::null(), &mut ty, std::ptr::null_mut(), &mut bytes) };
        let mut buf: Vec<u16> = vec![];
        while code == ERROR_SUCCESS || code == ERROR_MORE_DATA {
            buf = vec![0u16; (bytes as usize).div_ceil(2) + 1];
            let mut len = bytes;
            code = unsafe { RegQueryValueExW(h, n.as_ptr(), std::ptr::null(), &mut ty, buf.as_mut_ptr().cast(), &mut len) };
            if code == ERROR_SUCCESS { buf.truncate((len as usize) / 2); break; }
            if code != ERROR_MORE_DATA { break; }
            bytes = len.max(bytes + 2); // the value grew between the two calls
        }
        unsafe { RegCloseKey(h) };
        match code {
            ERROR_SUCCESS => {}
            ERROR_FILE_NOT_FOUND => return Ok(None),
            c => return Err(err(&format!("Couldn't read HKCU\\{sub}\\{name}"), c)),
        }
        if ty != SZ && ty != EXPAND_SZ { return Err(format!("HKCU\\{sub}\\{name} isn't a text value (type {ty})")); }
        while buf.last() == Some(&0) { buf.pop(); }
        String::from_utf16(&buf).map(|s| Some((ty, s))).map_err(|_| format!("HKCU\\{sub}\\{name} isn't valid text"))
    }

    /// A REG_DWORD value; None when missing or another type.
    pub fn dword(sub: &str, name: &str) -> Option<u32> {
        let h = open(sub, KEY_QUERY_VALUE).ok()??;
        let n = wide(name);
        let (mut ty, mut v, mut len) = (0u32, 0u32, 4u32);
        let code = unsafe { RegQueryValueExW(h, n.as_ptr(), std::ptr::null(), &mut ty, (&mut v as *mut u32).cast(), &mut len) };
        unsafe { RegCloseKey(h) };
        (code == ERROR_SUCCESS && ty == REG_DWORD).then_some(v)
    }

    pub fn set(sub: &str, name: &str, ty: u32, text: &str) -> Result<(), String> {
        let h = open(sub, KEY_SET_VALUE)?.ok_or_else(|| format!("HKCU\\{sub} doesn't exist"))?;
        let data = wide(text);
        let code = unsafe { RegSetValueExW(h, wide(name).as_ptr(), 0, ty, data.as_ptr().cast(), (data.len() * 2) as u32) };
        unsafe { RegCloseKey(h) };
        if code == ERROR_SUCCESS { Ok(()) } else { Err(err(&format!("Couldn't write HKCU\\{sub}\\{name}"), code)) }
    }

    pub fn delete(sub: &str, name: &str) -> Result<(), String> {
        let Some(h) = open(sub, KEY_SET_VALUE)? else { return Ok(()) };
        let code = unsafe { RegDeleteValueW(h, wide(name).as_ptr()) };
        unsafe { RegCloseKey(h) };
        if code == ERROR_SUCCESS || code == ERROR_FILE_NOT_FOUND { Ok(()) } else { Err(err(&format!("Couldn't delete HKCU\\{sub}\\{name}"), code)) }
    }

    /// Tells running programs (Explorer, so new terminals) that the environment changed.
    pub fn broadcast_env() {
        use windows_sys::Win32::UI::WindowsAndMessaging::{SendMessageTimeoutW, SMTO_ABORTIFHUNG, WM_SETTINGCHANGE};
        let env = wide("Environment");
        let mut res = 0usize;
        unsafe { SendMessageTimeoutW(0xFFFF as _, WM_SETTINGCHANGE, 0, env.as_ptr() as isize, SMTO_ABORTIFHUNG, 3000, &mut res) };
    }
}

/// Applies `f` to a user registry text value (type and unexpanded text kept); Some(new) writes it, empty deletes it.
/// Err (value unreadable, write refused) leaves the value untouched. Returns whether it changed.
#[cfg(windows)]
fn edit(sub: &str, name: &str, f: impl FnOnce(Option<&str>) -> Option<String>) -> Result<bool, String> {
    let cur = reg::get(sub, name)?;
    let Some(new) = f(cur.as_ref().map(|c| c.1.as_str())) else { return Ok(false) };
    if new.is_empty() { reg::delete(sub, name)?; } else { reg::set(sub, name, cur.map_or(reg::EXPAND_SZ, |c| c.0), &new)?; }
    Ok(true)
}

/// Puts `dir` first on the user PATH (HKCU\Environment). Ok(true) when it changed.
#[cfg(windows)]
pub fn dword(sub: &str, name: &str) -> Option<u32> { reg::dword(sub, name) }

#[cfg(windows)]
pub fn user_path_prepend(dir: &str) -> Result<bool, String> {
    let r = edit("Environment", "Path", |c| { let n = path_prepend(c, dir); (Some(n.as_str()) != c).then_some(n) });
    if matches!(r, Ok(true)) { reg::broadcast_env(); }
    r.map_err(|e| format!("Left your PATH alone: {e}."))
}

/// Takes `dir` off the user PATH. Ok(true) when it changed.
#[cfg(windows)]
pub fn user_path_remove(dir: &str) -> Result<bool, String> {
    let r = edit("Environment", "Path", |c| c.and_then(|c| path_remove(c, dir)));
    if matches!(r, Ok(true)) { reg::broadcast_env(); }
    r.map_err(|e| format!("Left your PATH alone: {e}."))
}

/// Applies `f` to the cmd.exe AutoRun value (legacy hook).
#[cfg(windows)]
pub fn autorun_edit(f: impl FnOnce(Option<&str>) -> Option<String>) -> Result<bool, String> {
    edit(r"Software\Microsoft\Command Processor", "AutoRun", f)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prepend_is_idempotent_and_keeps_the_rest() {
        let s = r"C:\Users\Zoë\.claude-anchor\shim";
        let orig = r"%USERPROFILE%\bin;C:\Tools\;;D:\x";
        let added = path_prepend(Some(orig), s);
        assert_eq!(added, format!(r"{s};{orig}"));
        assert_eq!(path_prepend(Some(&added), s), added);
        assert_eq!(path_prepend(Some(r"C:\USERS\ZOË\.CLAUDE-ANCHOR\SHIM\;A"), s), format!("{s};A"));
        assert_eq!(path_remove(&added, s).as_deref(), Some(orig));
        assert_eq!(path_remove(orig, s), None);
        // moves a later copy to the front instead of duplicating it
        assert_eq!(path_prepend(Some(&format!(r"A;{s}\;B")), s), format!("{s};A;B"));
    }

    #[test]
    fn empty_and_missing_paths() {
        assert_eq!(path_prepend(None, r"C:\s"), r"C:\s");
        assert_eq!(path_prepend(Some(""), r"C:\s"), r"C:\s");
        assert_eq!(path_remove(r"C:\S\", r"c:\s").as_deref(), Some(""));
    }
}
