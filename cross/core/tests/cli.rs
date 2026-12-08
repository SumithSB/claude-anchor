use std::path::Path;
use std::process::{Command, Output};

fn anchor(home: &Path, cwd: &Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_anchor"))
        .args(args)
        .current_dir(cwd)
        .env("HOME", home)
        .env("USERPROFILE", home)
        .env("CLAUDE_ANCHOR_HOME", home.join(".claude-anchor"))
        .env("CLAUDE_ANCHOR_ROUTES", home.join(".claude-anchor").join("routes"))
        .env_remove("CLAUDE_CONFIG_DIR")
        .env_remove("CLAUDE_ANCHOR_OFF")
        .output()
        .unwrap()
}

fn out(o: &Output) -> String { String::from_utf8_lossy(&o.stdout).trim().to_string() }

#[test]
fn rule_which_and_exec_route_end_to_end() {
    let t = tempfile::tempdir().unwrap();
    let home = t.path().canonicalize().unwrap();
    let work = home.join("work");
    std::fs::create_dir_all(work.join("sub")).unwrap();
    let anchor_home = home.join(".claude-anchor");
    let wdir = anchor_home.join("accounts").join("work");
    std::fs::create_dir_all(&wdir).unwrap();
    let acct = |id: &str, name: &str, flag: &str, dir: &Path| serde_json::json!(
        {"id": id, "name": name, "flag": flag, "dir": dir, "pending": false});
    let cfg = serde_json::json!({"accounts": [acct("primary", "Personal", "a", &home.join(".claude")), acct("work", "Work", "b", &wdir)]});
    std::fs::write(anchor_home.join("config.json"), cfg.to_string()).unwrap();

    let o = anchor(&home, &home, &["rule", "add", work.to_str().unwrap(), "work"]);
    assert!(o.status.success(), "{}", String::from_utf8_lossy(&o.stderr));

    let o = anchor(&home, &home, &["which", work.join("sub").to_str().unwrap()]);
    assert_eq!(out(&o), wdir.to_str().unwrap());
    // Windows takes the home folder from the known-folder API, not USERPROFILE, so primary isn't the temp home there.
    if cfg!(unix) {
        let o = anchor(&home, &home, &["which", home.to_str().unwrap()]);
        assert_eq!(out(&o), home.join(".claude").to_str().unwrap());
    }

    let o = if cfg!(windows) {
        anchor(&home, &work, &["exec", "--", "cmd", "/C", "echo %CLAUDE_CONFIG_DIR%"])
    } else {
        anchor(&home, &work, &["exec", "--", "sh", "-c", "echo $CLAUDE_CONFIG_DIR $CLAUDE_ANCHOR_ACCOUNT"])
    };
    assert!(out(&o).starts_with(wdir.to_str().unwrap()), "{o:?}");
    if cfg!(unix) { assert!(out(&o).ends_with(" work")); }

    let o = anchor(&home, &work, &["exec", "--", "no-such-program-xyz"]);
    assert_eq!(o.status.code(), Some(127));
}

// The fake claude is a shell script; the Windows shim is covered by the CI smoke test (.github/scripts/windows-smoke.ps1).
#[cfg(unix)]
#[test]
fn shim_copy_routes_like_exec_and_a_loop_stops() {
    let t = tempfile::tempdir().unwrap();
    let home = t.path().canonicalize().unwrap();
    let (ah, fake) = (home.join(".claude-anchor"), home.join("fake"));
    std::fs::create_dir_all(ah.join("shim")).unwrap();
    std::fs::create_dir_all(&fake).unwrap();
    let shim = ah.join("shim/claude");
    std::fs::copy(env!("CARGO_BIN_EXE_anchor"), &shim).unwrap();
    std::fs::write(fake.join("claude"), "#!/bin/sh\necho \"cfg=$CLAUDE_CONFIG_DIR depth=$CLAUDE_ANCHOR_SHIM_DEPTH args=$1|$2\"\n").unwrap();
    { use std::os::unix::fs::PermissionsExt; std::fs::set_permissions(fake.join("claude"), std::fs::Permissions::from_mode(0o755)).unwrap(); }
    let run = |depth: &str| Command::new(&shim).args(["a b", "c"]).current_dir(&home)
        .env("HOME", &home).env("CLAUDE_ANCHOR_HOME", &ah).env("PATH", &fake).env("CLAUDE_ANCHOR_SHIM_DEPTH", depth)
        .env_remove("CLAUDE_CONFIG_DIR").env_remove("CLAUDE_ANCHOR_OFF").output().unwrap();
    let o = run("2");
    assert_eq!(out(&o), "cfg= depth=3 args=a b|c", "{o:?}");
    let o = run("8");
    assert_eq!(o.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&o.stderr).contains("started itself"), "{o:?}");
    // the same binary outside the shim folder is just the CLI; --pause (Windows sign-in window) only parses here, Unix execs
    let o = anchor(&home, &home, &["exec", "--pause", "--", "sh", "-c", "exit 3"]);
    assert_eq!(o.status.code(), Some(3));
}
