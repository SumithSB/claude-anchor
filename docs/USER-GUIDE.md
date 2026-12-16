# User guide

This guide walks through the common tasks in Anchor. For what the app touches on disk and the settings reference, see the [README](../README.md).

Contents:

- [Windows and Linux](#windows-and-linux)
- [First run](#first-run)
- [The menu](#the-menu)
- [Adding accounts](#adding-accounts)
- [Adding a Codex account](#adding-a-codex-account)
- [Switching the default account](#switching-the-default-account)
- [Folder rules and overflow](#folder-rules-and-overflow)
- [Reading the rings](#reading-the-rings)
- [Fresh resets](#fresh-resets)
- [Refresh settings](#refresh-settings)
- [Pop-out window](#pop-out-window)
- [Floating button](#floating-button)
- [Continuing a conversation](#continuing-a-conversation)
- [Troubleshooting](#troubleshooting)

## Windows and Linux

The Windows and Linux app does the same work as the macOS app: accounts, folder rules, limits, usage and Continue. Most tasks in this guide work the same way. These are the differences.

- **Tray icon instead of menu bar.** The anchor is in the system tray. Click it to open the menu. On Linux the tray sends no click events, so use **Open** in its right-click menu. On Windows the icon may be under the overflow arrow (^) until you pin it to the taskbar.
- **Right-click menu.** It has Open, Floating button, Start at login and Quit.
- **Keep window open instead of pop-out.** The pin button in the header keeps the menu open when you click somewhere else. It does not open a separate panel.
- **Ctrl+Alt+A instead of ⌥⌘A.** It shows or hides the floating button. Wayland has no floating button and no hotkey.
- **Floating button opens the main window.** Clicking the button opens the full menu next to it. There is no glance card.
- **Continue opens a terminal.** On Windows it opens Windows Terminal if it is installed, or else a new PowerShell window. On Linux it uses the first terminal it finds. Set the `TERMINAL` environment variable to choose one.
- **Recycle Bin instead of Trash.** On Windows, removing an account moves its folder to the Recycle Bin. On Linux it goes to Trash.
- **Restart terminals after install.** Open a new terminal before you run `claude`. A terminal that was already open does not load the shell hook (on Windows, it does not have the new PATH).
- **Routed shells.** On Linux, `claude` is routed in bash, zsh and fish. fish is set up only if `~/.config/fish` exists when you install; run `anchor install` again after installing fish. On Windows, every shell is routed (PowerShell, cmd.exe, Git Bash) because `~\.claude-anchor\shim` is first on your user PATH and holds a `claude.exe` that picks the account and then starts the real Claude Code. It needs no profile script, so it works under PowerShell's Restricted policy. In any other shell, run `anchor exec -- claude` with the full path to `anchor`.
- **Sign-in opens a console window.** On Windows, adding or re-signing an account opens a console that shows Claude Code's link and prompts. If sign-in fails it stays open with the exit code, so you can read the error. Cancel in the app closes it.
- **Use the `anchor` CLI from a terminal.** Account, rule, limit and usage commands are listed in the [command line section](../README.md#command-line-windows-and-linux) of the README.

## First run

1. Install the app with the [installer or Homebrew](../README.md#install). The app opens from the menu bar.
2. If you have VS Code or Cursor installed, the app turns on routing for them. Your editor settings are backed up first, as `settings.json.anchor-backup`. You can turn this off in Settings > "Use in VS Code and Cursor".
3. Your existing Claude Code login is the primary account. It stays in `~/.claude`, and you don't need to change anything for it.
4. To use a second account, [add it](#adding-accounts). Until you add one, the menu asks you to add an account to start.
5. The [floating button](#floating-button) appears at the bottom right of the screen. Hide it in Settings or with ⌥⌘A.

## The menu

Click the anchor in the menu bar. The window is a fixed height and scrolls. From top to bottom:

- **Header:** the app name, how many accounts are routed, the Updated line, and two buttons: pop-out and refresh.
- **Harbor switcher:** your accounts as berths. See [Switching the default account](#switching-the-default-account).
- **Fresh card:** "Full 5-hour window on" with a chip for each fresh account; click a chip to anchor there. When only the account you're on is fresh, a teal card says "<Name> has a full 5-hour window" and that your limit just reset.
- **Account card:** the default account, with its 5-hour and weekly rings.
- **Usage card:** tokens for Today, 7 days or 30 days, by account, project or model. Accounts on a Pro, Max or Team plan pay a flat fee, so the card shows no dollars for them. **Settings > Usage > Show API-price estimates** adds what the same usage would cost at API prices.
- **Last conversation card:** see [Continuing a conversation](#continuing-a-conversation).
- **Bottom bar:** **Accounts**, **Rules**, **Settings**, and a Quit button.

Accounts, Rules and Settings open as panes. Each pane groups its rows in cards under a small caption, with a note below. Click the back button at the top left to return.

Settings has four cards:

- **General:** launch at login, bell sound, auto-switch near limit, and use in VS Code and Cursor.
- **Limits:** how often limits refresh, and the fresh-reset notification.
- **Usage:** show API-price estimates. Off by default on Pro, Max and Team plans.
- **Floating button:** show the button (⌥⌘A), snap to screen edges, fade when idle, and show on every Space.

## Adding accounts

1. Open the menu and choose **Accounts**, then click **Add account**, the last row of the Signed in card.
2. Sign in with the Claude account you want to add. Each extra account gets its own folder under `~/.claude-anchor/accounts/`.
3. The account appears as a berth in the harbor switcher. Its limits start showing after the next refresh.

Each account's login is kept by Claude Code itself: in the Keychain on macOS, in the account's `.credentials.json` on Windows and Linux. Use an account's ⋯ menu to rename it, change its flag, reorder it with **Move up** and **Move down**, or remove it. You can also right-click an account in the menu to remove it. Removing the primary account takes it out of Anchor and signs it out unless you untick that; `~/.claude` itself is not changed. **Bring back ~/.claude** under the list adds it again. Its history stays in `~/.claude-anchor/accounts/` until you delete it.

## Adding a Codex account

Codex accounts work like Claude accounts, with their own default and folder rules. Codex support is macOS only for now.

1. Install the Codex CLI (`codex`), or the Codex extension in VS Code or Cursor. The app looks for the CLI in `~/.local/bin`, `/opt/homebrew/bin` and `/usr/local/bin`, on your login shell's PATH, and in the Codex extension folder of VS Code or Cursor.
2. Open the menu, choose **Accounts**, then click **Add account**. Choose **Codex** as the type. If Codex is unavailable with "Install Codex first", the app can't find the CLI. Install it, then try again.
3. Sign in. The app runs `codex login`, which opens the sign-in page in your browser. Finish it there. Only one Codex sign-in runs at a time, so finish any other Codex sign-in first.
4. Add folder rules for Codex. Open **Rules** and use the Codex list, under its own Codex heading. Add folders as in [Folder rules and overflow](#folder-rules-and-overflow). A Codex rule uses a Codex account, and a Claude rule for the same folder is separate.
5. To change the Codex default, select **Codex** above the harbor, then drag the anchor onto a berth or click one.

If `~/.codex` is already signed in, it appears as the Codex account on its own. It is the Codex primary, and it keeps its login and history. If you remove it in Anchor, it is not added again, even while `~/.codex` is still signed in. To undo, click **Bring back ~/.codex** under the Codex list in Settings > Accounts.

### Use Codex in VS Code and Cursor

The Codex extension can't follow folder rules. It can follow the Codex default account instead.

1. Open **Settings** and turn on **VS Code Codex follows the Codex default**. It is off by default. The first change backs up `settings.json` as `settings.json.anchor-backup`.
2. Reload the window so the change applies. In VS Code, run **Developer: Reload Window**.

With the setting on, every VS Code window uses the Codex default account, because folder rules don't apply inside VS Code. Changing the Codex default also takes effect after a reload.

## Switching the default account

The default account is where new Claude Code sessions start. The harbor switcher shows your accounts as berths on a chain, with the anchor on the default.

- **Drag** the anchor onto another account's berth.
- Or **click** a berth. The anchor sails there.
- Arrow keys work too.

Running sessions keep the account they started with. A change applies to the next session you start.

With a few accounts, the berths are roomy. With more, they get compact. Past about six accounts, the berths scroll along a quay. Use the arrows at the edges, or drag the anchor toward an edge to scroll. An **Add berth** appears when there is room for one more account. Long account names are cut short with an ellipsis.

## Folder rules and overflow

Folder rules send a folder, and everything inside it, to a specific account.

1. Open **Rules**. In the Folders card, click **Add folder**, or drop a folder from Finder onto that row.
2. Pick the account it should use from the menu in the rule's row.
3. Turn on **Overflow** if the folder may use the default account when its own account is near its limit.

Use the ⋯ menu on a row to change or remove the rule. The **Default** card shows the account every other folder uses.

When rules overlap, the most specific one wins. A rule for `~/Work/client-a` beats a rule for `~/Work`. Folders with no rule use the default account.

Rules show a status line when their account is near its limit. If the account has used most of its window, the line says so.

**Overflow:** when the active account nears its limit, the app moves the default to an account with headroom. If an account is over its limit, the overflow goes to a [fresh account](#fresh-resets) first when one is available.

## Reading the rings

Each account has two rings, one for the 5-hour limit and one for the weekly limit. The ring fills as you use the window.

- **Teal:** fine.
- **Amber:** 75% and above.
- **Red:** 90% and above.

The number next to a ring is the percentage used. The colour is a guide, so check the number when it matters.

The floating button's ring shows the 5-hour usage of the default account only.

## Fresh resets

An account is **fresh** when its 5-hour window has reset and it has not been used since. A fresh account has a full window available, so it is free to use. This works for the account you're on as well as the others.

Where you'll see it:

- A teal **FRESH** badge on the account's berth.
- In the menu, a **Full 5-hour window on** card with a chip for each fresh account (up to three, then "+N"). Click a chip to make that account the default. When only the account you're on is fresh, a teal card says "<Name> has a full 5-hour window" instead.
- A teal glow and ↻ badge on the floating button. The glow pulses five times, then stays lit.
- "ready now" under a fresh account's berth.

Every other berth shows when its 5-hour window resets, such as "resets in 1h 39m", so you can see which account frees up next.
- A notification: "<Name>'s 5-hour window reset. Full window available." For the account you're on, it says "<Name>'s 5-hour window reset. You're on a full window."

To turn the notification off, open Settings and turn off the fresh-reset notification. The config key is `notifyFresh`.

## Refresh settings

The app refreshes limits on a timer. You can see when they were last updated.

- **Refresh button:** in the header. It spins while the refresh runs.
- **Updated line:** under the title, for example "Updated 2 min ago". It turns amber when the data is outdated.
- **On open:** the popover refreshes when you open it, if the data is more than 30 seconds old.

To change the interval, open **Settings > Refresh limits** and pick one:

- **5 min:** the default.
- **15 min**
- **Manual only:** refresh with the button.

There is no faster choice: Anthropic allows about one usage check every 5 minutes per account, and refuses the rest. After a refusal Anchor waits at least 5 minutes before asking again and keeps showing the last numbers. A 30 s or 1 min setting from an older version moves to 5 min.

The config key is `refreshSeconds`, in seconds. `0` means manual.

## Pop-out window

Pop the full menu out of the menu bar when you want it to stay open.

1. Click the pop-out button in the menu's header.
2. The menu opens in a small floating panel that stays above other windows. It doesn't take focus from the app you're in, and no Dock icon appears.
3. Close the panel to return to the menu bar.

## Floating button

The floating button is on by default. It is a 44 pt round button that starts at the bottom right of the screen. Drag it anywhere; it stays above other windows.

What the parts mean:

- **Ring:** 5-hour usage of the default account.
- **Flag badge:** the account's flag.
- **Teal glow and ↻ badge:** the account you're on, or another account, has a full 5-hour window.
- **Red badge:** usage is 90% or more.

Hover over it for a tooltip with the account and its usage. It adds "full 5h window" when the account you're on is fresh. Click it to open a small glance card:

- The harbor, to switch the default account.
- The 5-hour and weekly bars.
- "<Name> has a full 5-hour window", when the account you're on is fresh.
- **Anchor at <Name> · full 5h**, shown when another account has a fresh 5-hour window. Click it to make that account the default.
- **Open full menu →**, which opens the menu bar menu, and a refresh button.

Settings for the button, under **Settings > Floating button**:

- **Show floating button** (`floatingButton`, on by default). ⌥⌘A also shows or hides it.
- **Snap to screen edges** (`floatingSnap`, on).
- **Fade when idle** (`floatingFade`, off).
- **Show on every Space** (`floatingAllSpaces`, on).

The button remembers where you left it (`floatingX` and `floatingY`).

## Continuing a conversation

Use this when a conversation has hit the limit on one account and you want to keep going on another.

1. Find the **Last conversation** card in the menu. It shows the folder the conversation is in.
2. Pick the target account from the menu below the folder. Fresh accounts are listed first.
3. Click **Continue on <Name>**.

The app copies the transcript to that account and resumes it in a new Terminal tab, with the full history. A confirmation appears when it is done.

If the conversation ran in VS Code or Cursor, there is no Terminal tab. On macOS the app copies the transcript and makes the target account the default instead. Close the conversation's tab in VS Code, then click **Reopen in VS Code**; it opens again on the new account with its history. A tab that is still open keeps its old account, because a running Claude Code session can't change account. If a folder rule pins that folder to another account, the app says so and changes nothing. Change the rule in **Rules** first.

The continued conversation runs on the target account, so its usage is counted there.

## Troubleshooting

### `brew` refuses to load the cask from an untrusted tap

`Error: Refusing to load cask sumithsb/tap/anchor from untrusted tap sumithsb/tap` comes from newer Homebrew, which only loads casks from taps you trust. If you trusted the old `claude-anchor` cask, that doesn't cover `anchor`. Trust the tap once, then upgrade:

```sh
brew trust sumithsb/tap
brew update && brew upgrade --cask anchor
```

From 0.8.1, **Update now** in Anchor does this for you.

### `brew upgrade` says the cask is not installed

`Error: Cask 'anchor' is not installed` means Homebrew didn't install the app on this Mac (it came from the curl installer, a zip or a source build). Re-run the curl installer to upgrade, or switch to Homebrew:

```sh
brew install --cask --force sumithsb/tap/anchor
```

After that, `brew upgrade --cask anchor` works. Your settings and accounts in `~/.claude-anchor` are kept either way.

### `brew upgrade` says the app source is not there

`Error: sumithsb/tap/anchor: It seems the App source '/Applications/Claude Anchor.app' is not there.` means Homebrew still remembers an older install, but the app was updated another way (the curl installer or a zip). Reinstall over it:

```sh
brew install --cask --force sumithsb/tap/anchor
```

From 0.8.2, **Update now** in Anchor does this for you when the upgrade fails. Your settings and accounts are kept.

### The menu is not updating

- Look at the **Updated** line. If it is amber, the data is old.
- Click the refresh button.
- Check **Settings > Refresh limits**. If it is set to **Manual only**, the numbers change only when you refresh.
- Make sure the account is signed in to Claude Code. The app reads the login that Claude Code keeps (the Keychain on macOS, `.credentials.json` on Windows and Linux), and it never refreshes tokens itself. Run `claude` once in that account; Claude Code refreshes the token.
- If the network is down or `api.anthropic.com` can't be reached, the numbers stay as they were until it comes back. Readings under 10 minutes old are shown as they are. Older ones are dimmed with a note: "Couldn't reach Anthropic", "Anthropic is limiting usage checks" (too many requests; the app waits for the time Anthropic asks for, usually a few minutes, before trying that account again) or "Anthropic's usage service returned an error", each with the age of the numbers.
- **Updated** changes only when a check really succeeds.

### An account says its limits are out of date or its sign-in expired

Anchor reads limits with Claude Code's own login and never refreshes that login itself, because refreshing would replace the login Claude Code is using. A login that hasn't been used for a while expires, and Anchor then shows the last numbers Claude Code saved, marked as out of date. A 5-hour window that has reset since then reads as unused.

To fix it, use the account once: start `claude` in a folder routed to it, or click **Sign in again** on the account. Then click refresh.

### A session is on the wrong account

- A running session keeps its account. Start a new session after you change the default or a folder rule.
- To see which account a session uses, run `/status` in it, or check `$CLAUDE_ANCHOR_ACCOUNT`. Don't go by `~/.claude.json`: it always belongs to your primary account.
- In a terminal, run `anchor-which` in the folder to see which account `claude` will use there.
- If `CLAUDE_ANCHOR_OFF=1` is set, or `CLAUDE_CONFIG_DIR` is already exported in the shell, the shell function is bypassed. Unset them to route through the app again.
- In VS Code or Cursor, check that the setting "Use in VS Code and Cursor" is on. New conversations follow the default account and folder rules.

### Windows: `claude` isn't routed, or starts the wrong account

- Open a new terminal. One that was open during install doesn't have the new PATH.
- Run `where claude` (cmd.exe) or `(Get-Command claude -All).Source` (PowerShell). The first line should be `...\.claude-anchor\shim\claude.exe`. If another `claude` comes first, it is usually in the system PATH, which Windows searches before your user PATH. Remove it or ask your administrator to, then open a new terminal.
- `claude` says "started itself": some other `claude` on your PATH runs `claude` again. Find it with the command above and remove it. `CLAUDE_ANCHOR_OFF=1` skips routing for one shell.
- Anchor finds Claude Code in `~\.local\bin`, `%APPDATA%\npm` and `%LOCALAPPDATA%\Programs\claude`, then along the PATH, and only runs `claude.exe`, `claude.cmd` or `claude.bat`. If your install is something else, say so in an issue.
- PowerShell prints "running scripts is disabled" at start: a profile still has our line and the policy changed. Run `anchor install` again; it removes the line when scripts are blocked.
- A Claude session that is open when you update keeps the old shim running; the update still works and the old copy is cleaned up later.

### Windows: signing in an account fails

The sign-in window stays open after a failure and shows the exit code. Copy what it says into an issue. If no window appears, check that `claude` runs in a terminal (`claude --version`), then try again from **Accounts**.

### Notifications do not appear

- Check the fresh-reset notification setting (`notifyFresh`) in Settings.
- Check macOS notification permission for Anchor in System Settings > Notifications.

### Uninstall

Use the uninstall command in the [README](../README.md#uninstall). It removes the app, the `~/.zshrc` line and the editor settings for Claude and Codex, and asks before it deletes `~/.claude-anchor`. Your `~/.claude` folder is not changed.
