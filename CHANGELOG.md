# Changelog

All notable changes to Claude Anchor are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

## [0.8.3] - 2026-12-16

### Changed

- **The harbor is the menu's switcher again, as in 0.6 and 0.7.** Drag the anchor onto a berth, or click one, to change the default account. It's on unless you turned it off; Settings > Appearance > **Show the harbor scene in the menu** switches between it and the account list. On macOS, Windows and Linux.

## [0.8.2] - 2026-12-16

### Changed

- **macOS: every account in the menu has an anchor dial.** Accounts other than the default show the floating button's dial (the anchor, ringed by that account's 5-hour usage) instead of a plain Anchor button. Click it to make that account the default.

### Fixed

- **Update now recovers from a stuck Homebrew upgrade.** If Homebrew remembered an older install that was later updated outside Homebrew, `brew upgrade` stopped with "App source … is not there". Update now falls back to reinstalling the cask over it; settings and accounts are kept.

## [0.8.1] - 2026-12-15

### Added

- **macOS: remove any account, including `~/.claude` and `~/.codex`.** Every account's ⋯ menu in Settings > Accounts has **Remove**, and so does right-clicking an account in the menu. The confirmation shows in the panel. Removing the account that is `~/.claude` or `~/.codex` takes it out of Anchor and, unless you untick it, signs it out; the folder itself, with your settings and history, is never changed. Any other account is signed out and its folder goes to the Trash, as before. You can now remove your only Codex account; its folder rules go with it.
- **macOS: bring back a removed `~/.claude` or `~/.codex`.** Settings > Accounts shows **Bring back** under the list when one was removed. It comes back signed in if its login is still there, otherwise as "Not signed in" with a Sign in button. Its folder rules don't come back.

### Changed

- **macOS: the menu shows dials for the default account.** The default account's 5-hour and weekly limits are round dials, like the floating button's, in the menu bar menu and the pop-out window, instead of thin bars.

### Fixed

- **Limits stop getting stuck at fast refresh rates.** Anthropic allows about one usage check every 5 minutes per account. At 30 s or 1 min most checks were refused, and because Anthropic's refusal says "retry after 0 seconds", Anchor asked again after 30 seconds and the dial stayed stale. The 30 s and 1 min choices are gone (saved ones move to 5 min), and after a refusal Anchor waits at least 5 minutes.
- **Homebrew updates work on newer Homebrew.** Homebrew now refuses casks from taps you haven't trusted, and trusting the old `claude-anchor` cask doesn't cover `anchor`. **Update now** runs `brew trust sumithsb/tap` first; the README and user guide show it too. On 0.8.0, run `brew trust sumithsb/tap` once before `brew upgrade --cask anchor`.
- **macOS: removed and signed-out accounts no longer come back.** The `~/.codex` account was added again from its `auth.json` every time the menu opened, so it could never be got rid of. Once removed, it stays removed. Signing out of `~/.claude` or `~/.codex` used to leave the account behind with no way to delete it; it now shows as "Not signed in" and can be removed.
- **macOS: every Keychain copy of a removed account's login is deleted,** not only the first.

## [0.8.0] - 2026-12-12

### Changed

- **Claude Anchor is now Anchor.** The app, menus, installers and release files use the new name. Settings, accounts, folder rules and usage history in `~/.claude-anchor` carry over. The installers remove the old "Claude Anchor" app; on Windows, start at login carries over.
- **A native look on every platform.** System colours with the orange accent as before. Settings > Appearance picks another accent (presets, the system accent or any colour), light or dark, and whether the harbor scene shows. Limit bars are grey, then amber from 75% and red from 90%, whatever the accent.
- **The menu shows a list of accounts.** The default account comes first with its 5-hour and weekly bars; every other account has its usage and an Anchor button. Reset times are clock times ("Resets 14:40"), with the countdown on hover. The header is two lines: name, then accounts and when limits were last updated.
- **Settings open in their own window**, with General, Appearance, Accounts, Folder rules and About in a sidebar. Menu rows at the bottom open it.

### Added

- **The installed version is shown** at the bottom of the menu and in Settings > About.
- **Update check.** Every 6 hours the app asks GitHub for the latest release (one anonymous request; can be turned off in About). When a newer version is out, an Update button shows in the menu header, the pop-out window and the floating panel, and in About; one click updates: through Homebrew if you installed with it, otherwise the installer, which checks the download and restarts the app. On Linux it opens the download page.
- **New in card** once after an update, with a link to the release notes.
- **Copy diagnostics** in About: versions, counts and settings for a bug report, with no names, emails, folders or tokens.

### Fixed

- **Removed accounts no longer show in Usage.** Today, 7 days and 30 days leave out a removed account's usage in every grouping (account, project and model).
- **Codex limits update without a new Codex run (macOS).** Anchor asks Codex itself for the current limits, at most every 5 minutes per account, instead of only reading them from the last session on this Mac. Signing in again was never the fix: the numbers stayed put until Codex ran here. Needs Codex 0.177 or later; older versions keep the session numbers.
- **Codex's 30-day window is labelled as one.** The free plan has a single 30-day window; it no longer shows as "Weekly".
- Keyboard: Cmd/Ctrl-R refresh, Cmd/Ctrl-comma settings, Cmd/Ctrl-Q quit; on macOS Cmd-1 and Cmd-2 switch between Claude and Codex.

## [0.7.0] - 2026-12-08

### Added

- **Codex accounts (macOS).** Add ChatGPT accounts for the Codex CLI next to your Claude accounts. Codex accounts have their own default and folder rules, switched with **Claude | Codex** above the harbor.
- **`codex` is routed by folder** in zsh, the same way `claude` is. `anchor-which --codex` shows which account `codex` would use in a folder.
- **Codex limits and usage** from Codex's own session files on this Mac. The app makes no network call for Codex. Limits update when Codex runs on that account.
- **VS Code and Cursor, opt-in.** A setting makes the Codex extension use the Codex default account. It applies after you reload the window. Folder rules don't apply inside VS Code.
- **Rate-limit back-off.** When Anthropic answers a usage check with "too many requests", the app waits for the time it asks for (5 minutes if none is given, between 30 seconds and 1 hour) before asking that account again, including on a manual refresh. A fresh sign-in is not held back by the old login's wait. Tokens are never stored for this.
- **Windows: `claude` is routed in every shell.** The installer puts a small `claude.exe` in `~/.claude-anchor/shim` and puts that folder first on your user PATH. PowerShell, cmd.exe and Git Bash reach the right account without a profile script, so PowerShell's Restricted execution policy no longer matters. Tested on Windows x64 and ARM CI machines with a stand-in `claude`, not yet on a real PC.
- **Windows on ARM** is accepted by the installer (Windows 11 runs the x64 build through emulation), and 32-bit PowerShell on 64-bit Windows is recognized. The installer writes a log to `%TEMP%\claude-anchor-install.log`, waits for the old app to quit, and warns if another `claude` earlier on the PATH would win.

### Changed

- **macOS and Windows: the header counts accounts that are signed in.** "Routing 3 accounts" no longer includes an account that was added but never signed in.
- **A failed limits check no longer dims a recent reading.** If the newest numbers (the last reading or Claude Code's own saved ones) are under 10 minutes old, they are shown as they are, with no warning. Older ones stay dimmed with a note that says what went wrong and how old the numbers are: "Couldn't reach Anthropic", "Anthropic is limiting usage checks" or "Anthropic's usage service returned an error". "Updated" moves only when a check really succeeds.
- **macOS: a quieter dial.** After a failed check, window focus and the pop-out timer no longer ask again straight away: automatic checks wait at least 30 seconds after the last attempt. The refresh button is not limited.
- **macOS: waits for the network after wake.** A check made right after the Mac wakes waits for Wi-Fi to come back instead of failing at once.
- **Windows and Linux: the tray picks up changes made with the `anchor` command.** Removing an account or adding a rule in a terminal now shows in the tray, instead of the tray writing the old list back on its next save.
- **Windows: sign-in opens a console window** that shows Claude Code's link and prompts and stays open, with the exit code, if sign-in fails. Cancel ends Claude Code too.
- **Windows: finding `claude`.** The app looks in the usual install folders, then along your PATH in order, and accepts only `claude.exe`, `claude.cmd` and `claude.bat`. npm's extensionless script and `claude.ps1` are never used, so a Restricted execution policy can't block it. The old cmd.exe AutoRun macro is removed when you update. The PowerShell profile line is kept only where PowerShell is allowed to run scripts, and a profile that only held that line is deleted.
- Uninstall removes the Codex setting from VS Code and Cursor, but only when it points at Claude Anchor's Codex wrapper. Codex account folders are kept, like `~/.claude-anchor`.

### Fixed

- Codex keyring-backed logins are checked with `codex login status` when no sign-in file exists.
- Signing out of the primary Codex account clears its displayed identity.

### Security

- Symlinked Codex account folders cannot be removed, preventing logout or credential deletion in another folder.
- Removing a Codex account signs it out and deletes its sign-in file before the folder goes to the Trash, so no refresh token ends up there.
- Only token counts, the folder and the model are kept from Codex's session files. Conversation text is never stored.
- Codex sign-in tokens never leave `auth.json`. The app shows only the email, plan and account ID.
- A Codex account folder links only `config.toml`, `AGENTS.md`, `skills`, `rules` and `hooks.json` from `~/.codex`. Logins and history are never shared.

## [0.6.3] - 2026-11-09

### Fixed

- macOS: removing an account from the menu bar panel didn't work. **Remove** in the Accounts pane, and **Sign out** on the main account, now ask for confirmation inside the panel instead of in a separate window.
- Includes everything in 0.6.2, which was not published as its own release.

## [0.6.2] - 2026-11-02

### Fixed

- The usage dial no longer disappears after the lid has been shut for a few hours or the network drops while you move between connections. When live numbers can't be fetched (offline, an access token that lapsed while the Mac slept, the keychain not ready right after wake), the newest numbers on hand, the last reading or Claude Code's cache, stay on screen dimmed with a note. An error replaces the dial only when there are no numbers at all.
- A lapsed sign-in now keeps the numbers and puts "Sign in again" next to the note. Claude Code renews the token the next time it runs on that account.
- No 5-hour window running (after a long idle stretch) reads as 0% used instead of hiding the ring.
- The main account is no longer marked signed out, with its limits wiped, when its sign-in is read at a bad moment: `~/.claude.json` caught while Claude Code was rewriting it, or the keychain still locked after wake. It now takes a clean file with no account and no keychain item. Windows and Linux apply the same rule to `.credentials.json`.
- macOS: the floating button comes back on screen when a display is unplugged, the lid shuts onto an external monitor, or the Mac wakes. It returns to its saved spot when that display is back.

## [0.6.1] - 2026-10-21

### Fixed

- macOS: `claude` and new VS Code or Cursor conversations run on the routed account again. In 0.6.0 the conversation sync overwrote the chosen account, so Claude Code started in an empty folder named after the project (for example `-Users-me-proj` inside the project). Every new terminal or editor window looked signed out, and because no session used the real accounts, their sign-ins went stale and the app showed no limits and "Not updated yet".
- After updating, open a new terminal (or run `source ~/.claude-anchor/anchor.zsh`). Terminals opened under 0.6.0 keep the old `claude`. VS Code and Cursor pick up the fix on their own.
- If you used 0.6.0, delete the folders it left behind. Each is named after the folder `claude` ran in, with every `/` turned into `-` (for example `-Users-me-proj`), and sits inside that folder, which can be a subfolder of a project. Check `git status` too, so none gets committed. Conversations started there are in their `projects` subfolder.

## [0.6.0] - 2026-10-20

### Added

- Linux: `claude` is routed in fish, through `~/.config/fish/conf.d/claude-anchor.fish` (only when fish's config folder exists).
- Windows: `claude` is routed in cmd.exe, through a doskey macro in cmd's AutoRun registry value. An existing AutoRun command is kept, and uninstall removes only the macro.

### Changed

- Windows and Linux: the fresh card is one row of account chips, like the macOS app.

### Fixed

- macOS: conversations in folders whose path is longer than 200 characters are now shared between accounts. The shell hook computed a different folder name from Claude Code's for those paths.

## [0.5.0] - 2026-10-19

### Added

- Every berth shows when its 5-hour window resets ("resets in 1h 39m"), not only accounts near their limit. Fresh accounts say "ready now".
- **Settings > Usage > Show API-price estimates** (`showAPIPrices`). Dollar estimates are hidden by default on Pro, Max and Team plans, which are a flat fee.
- **Reopen in VS Code** after continuing a VS Code or Cursor conversation on another account (macOS).
- `Anchor --self-test` runs the usage and limits self-tests, and CI runs it.

### Changed

- API-price estimates use current list prices: Opus 5.5, Sonnet 5, Haiku 5.5 (with its long-prompt tier), Fable, per-model cache reads, and 1-hour cache writes at 2x input. Costs already stored are re-priced once.
- Continue on a conversation from VS Code or Cursor anchors at the target account instead of opening Terminal. A folder rule that would keep it on the old account blocks this with a message (macOS).
- The fresh card is one row of account chips instead of a button per account (macOS).
- The pop-out can be minimized, and its width stays between 340 and 420 pt (macOS).
- The pop-out refreshes at least once a minute unless refresh is set to manual (macOS).

### Fixed

- Limits shown from old data no longer count usage from a window that has already reset. Such a window reads as unused.
- One failed limits check (a 429 or a network blip) keeps the last numbers quietly. "Couldn't reach Anthropic" shows only after 10 minutes (macOS).
- Much lower memory and CPU on macOS: with the pop-out open, 149 MB to 34 MB and 4.8% to 0.8% CPU. The harbor sea animates only while the anchor moves, the fresh glow pulses five times instead of forever, and unchanged usage isn't rewritten to disk.

## [0.4.2] - 2026-10-15

### Fixed

- Windows: `anchor.exe` and the tray app no longer need the Visual C++ Redistributable. Without it they couldn't start, and `install.ps1` stopped with "anchor install failed." The C runtime is now linked into the executables.
- `install.ps1` explains a missing system DLL instead of a bare failure.

## [0.4.1] - 2026-10-15

### Fixed

- Windows install no longer fails when VS Code or Cursor settings have comments after a value, `/* */` comments, or a byte order mark. Editor integration that can't be set up is now skipped with a message instead of stopping the install.
- `install.ps1` shows what `anchor install` printed, so a failure says why.

## [0.4.0] - 2026-10-15

### Added

- Windows 10/11 and Linux (x86_64) support. A tray app with the same harbor switcher, limit rings, usage, last-conversation card, Accounts, Rules and Settings panes, and floating button as the macOS app. Install with `install.ps1` on Windows or `install.sh` on Linux.
- `anchor` command line for Windows and Linux: `which`, `status`, `limits`, `usage`, `account`, `default`, `rule`, `editor`, `continue`, `install` and `uninstall`.
- `claude` is routed in bash, zsh and PowerShell through `anchor exec`, and in VS Code and Cursor through the `claude-wrapper` process wrapper.
- Release builds for Windows (setup.exe, MSI) and Linux (AppImage, deb), each with a `.sha256` checksum.

### Changed

- The macOS installer only picks the `ClaudeAnchor-*.zip` asset, so the Windows command-line zip on the same release is never used on a Mac.

### Notes

- Windows and Linux builds are unsigned. Windows SmartScreen asks once: More info, then Run anyway.
- On Wayland the floating button and the Ctrl+Alt+A shortcut aren't available. GNOME needs the AppIndicator extension to show the tray icon.
- cmd.exe and fish aren't routed yet. Use `anchor exec -- claude` there.

## [0.3.2] - 2026-10-15

### Added

- App icon: a white anchor on a clay tile, matching the logo in the menu. It shows in Finder, Spotlight, Launchpad and notifications. `scripts/make-icon.swift` regenerates `Resources/AppIcon.icns`.

### Fixed

- Building from source no longer leaves a second copy of the app in Spotlight and Launchpad. Builds go to `build.noindex/`, which macOS doesn't index.

## [0.3.1] - 2026-10-15

### Fixed

- Dragging the anchor right to left in the floating button's glance card no longer makes it jump. The card now resizes to fit its content instead of swapping in a second, scrolling copy.

## [0.3.0] - 2026-10-15

### Added

- Fresh resets. When an account's 5-hour window has reset and is unused, it is marked fresh: a teal FRESH badge on its berth, an "Anchor at <Name>" card in the popover (or a "<Name> has a full 5-hour window" card when only the account you're on is fresh), a teal glow and ↻ badge on the floating button, and a reset countdown for near-limit accounts (for example `92% · ↻ 22m`).
- Optional notification when an account's window resets: "<Name>'s 5-hour window reset. Full window available." For the account you're on: "You're on a full window." Turn it off in Settings (`notifyFresh`).
- Over-limit overflow prefers a fresh account.
- Refresh button in the header, which spins while refreshing, and an "Updated 2 min ago" line under the title (amber when outdated).
- Settings > Refresh limits: Live (every 30 s), 1 min, 5 min (default), 15 min, or Manual only (`refreshSeconds`). Live mode calls Anthropic's usage endpoint more often.
- The popover refreshes when opened if its data is older than 30 seconds.
- Pop-out window: move the full menu into a small floating panel. It stays above other windows, doesn't take focus and adds no Dock icon.
- Floating button: a draggable, always-on-top 44 pt round button, on by default, starting at the bottom right. Its ring shows the 5-hour usage of the default account, with a flag badge, a pulsing teal glow and ↻ badge when the account you're on or another account is fresh, and a red badge at 90% and above. Settings: show or hide (also ⌥⌘A), snap to screen edges, fade when idle (off by default), show on every Space. The position is remembered.
- Glance card: click the floating button for the harbor, the 5-hour and weekly bars, "<Name> has a full 5-hour window" when the account you're on is fresh, an "Anchor at <Name> · full 5h" button when another account is fresh, "Open full menu →" and a refresh button.
- Config keys in `~/.claude-anchor/config.json`, all optional: `refreshSeconds`, `notifyFresh`, `floatingButton`, `floatingSnap`, `floatingFade`, `floatingAllSpaces`, `floatingX`, `floatingY`.

### Changed

- Redesigned interface, the "Clay" palette: warm paper (light) and warm charcoal (dark) surfaces with a clay-orange accent. Rings show the 5-hour and weekly limits, teal when fine, amber from 75%, and red from 90%. Cards replace the old layout, with bottom navigation: Accounts, Rules, Settings, Quit. The orange is inspired by Claude's look and is not Anthropic branding.
- The "drop anchor" account switcher replaces the half-dial. Drag the anchor onto an account's berth to make it the default, or click a berth and the anchor sails there. Arrow keys work. It scales from one account to ten or more: roomy berths up to about four, compact berths up to about six, then a scrolling quay with arrows and edge auto-scroll. An Add berth appears when there is room, and long names are truncated.
- The "Last conversation" card replaces the unclear Continue on menu. It shows the folder, one account menu (fresh accounts first) and one button, "Continue on <Name>", which opens a new Terminal tab. A confirmation follows.
- Folder rules are restyled, and show a status line when their account is near its limit. Each rule is a row with the folder, an account menu, an Overflow switch and a ⋯ menu. "Add folder" also accepts a dropped folder, and a Default card shows the account every other folder uses. The large drop box is gone.
- Settings, Accounts and Folder rules share one pane style: uppercase captions, rounded cards, hairline rows, a footnote and a rounded back button. Settings is grouped into General, Limits and Floating button.
- The menu bar window has a fixed height of 640 pt and scrolls, with hidden scroll bars.
- The pop-out panel is quiet: it stays on top, doesn't take focus and adds no Dock icon.
- Accounts are reordered with "Move up" and "Move down" in the ⋯ menu instead of dragging. "Add account" is the last row of the Signed in card.

### Upgrading

- Homebrew: `brew update && brew upgrade --cask claude-anchor`.
- Curl installer: re-run the installer.
- Settings and accounts in `~/.claude-anchor` are untouched. Config files from earlier versions still load.

## [0.2.x] - not tagged

The git history has no 0.2.x version tags or version bumps. The commits below fall between 0.1.0 and 0.3.0, and are grouped here under 0.2.x.

### Added

- Shared conversation history per folder across accounts. Before `claude` starts, the folder's conversations are synced, so `--resume`, `-c` and the VS Code history list keep working after switching. Diverged copies are left alone.
- A per-session account indicator, `CLAUDE_ANCHOR_ACCOUNT`, so a session can tell which account it runs on.
- Source install shell hook (`CLAUDE_ANCHOR_FROM_SOURCE`) and a documented roadmap.
- A native macOS UI pass: grouped forms in the Accounts, Folder rules and Settings panes, native progress bars and switches, Increase Contrast support, and a 20-second tour video.
- Homebrew install and a "read first" install option in the README, which also explains what the app touches.

### Changed

- VS Code and Cursor are routed by default. On first launch, the app enables the Claude process wrapper when either editor is installed, backing up settings first.
- The tour is shown as an inline GIF in the README.
- Credits for claude-swap and brag in the README.
- Built with Swift tools 5.9 so CI and Xcode 15 can compile it, and SwiftUI views are marked MainActor for older SDKs. CI runs on macos-15.

## [0.1.0] - 2026-10-14

### Added

- Initial release: a macOS menu bar account switcher for Claude Code.
- Route Claude Code to the right account per folder, run accounts side by side, auto-switch near rate limits, continue a conversation on another account, and track usage by account, project and model.
- One-line install script, VS Code and Cursor routing through the process wrapper setting, and a zsh shell hook for the terminal.
