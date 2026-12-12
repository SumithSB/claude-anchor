//! Update check: one anonymous request to GitHub's public releases API. No account data, no identifier.

use std::time::Duration;

pub const REPO: &str = "SumithSB/claude-anchor";

/// The newest release's version, without the leading "v".
pub fn latest_release() -> Result<String, String> {
    let agent = ureq::AgentBuilder::new().timeout(Duration::from_secs(20)).build();
    let v: serde_json::Value = agent
        .get(&format!("https://api.github.com/repos/{REPO}/releases/latest"))
        .set("Accept", "application/vnd.github+json")
        .set("User-Agent", "anchor-update-check")
        .call()
        .map_err(|e| e.to_string())?
        .into_json()
        .map_err(|e| e.to_string())?;
    let tag = v["tag_name"].as_str().ok_or("No release found.")?;
    Ok(tag.trim_start_matches('v').to_string())
}

/// Numeric dotted compare; "0.10.0" is newer than "0.9.2". Anything unparsable is never newer.
pub fn is_newer(a: &str, than: &str) -> bool {
    let p = |s: &str| -> Option<Vec<u64>> {
        s.split('.').map(|x| x.chars().take_while(|c| c.is_ascii_digit()).collect::<String>().parse().ok()).collect()
    };
    let (Some(x), Some(y)) = (p(a), p(than)) else { return false };
    for i in 0..x.len().max(y.len()) {
        let (l, r) = (x.get(i).copied().unwrap_or(0), y.get(i).copied().unwrap_or(0));
        if l != r { return l > r; }
    }
    false
}

/// The Windows accent colour as "#RRGGBB"; None elsewhere or when it can't be read.
pub fn system_accent() -> Option<String> {
    #[cfg(windows)]
    {
        // AccentColor is 0xAABBGGRR.
        let v = crate::winenv::dword("Software\\Microsoft\\Windows\\DWM", "AccentColor")?;
        Some(format!("#{:02X}{:02X}{:02X}", v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF))
    }
    #[cfg(not(windows))]
    None
}

#[cfg(test)]
mod tests {
    use super::is_newer;
    #[test]
    fn versions() {
        assert!(is_newer("0.8.0", "0.7.0") && is_newer("0.10.0", "0.9.2") && is_newer("1.0", "0.99.9"));
        assert!(!is_newer("0.7.0", "0.7.0") && !is_newer("0.7", "0.7.0") && !is_newer("0.6.9", "0.7.0"));
        assert!(!is_newer("dev", "0.7.0") && !is_newer("0.8.0", "dev"));
        assert!(is_newer("0.8.0-beta", "0.7.0"));
    }
}
