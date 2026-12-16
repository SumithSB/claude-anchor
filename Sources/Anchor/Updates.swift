import SwiftUI
import AppKit

/// Version, update check and diagnostics. The check is one anonymous request to GitHub's public
/// releases API: no account data, no identifier.
@Observable @MainActor final class Updater {
    static let shared = Updater()
    static let repo = "SumithSB/claude-anchor"
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    static var releasesURL: URL { URL(string: "https://github.com/\(repo)/releases")! }

    var latest: String?
    var checking = false
    var failed = false
    var lastChecked: Date? = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date
    /// Set once after an update, until the "New in" card is dismissed.
    var showWhatsNew = false

    var updateAvailable: Bool { latest.map { Self.isNewer($0, than: Self.version) } ?? false }

    /// Records the running version; an upgrade since the last launch shows the "New in" card once.
    func noteLaunch() {
        let d = UserDefaults.standard, seen = d.string(forKey: "lastSeenVersion")
        if seen == nil { d.set(Self.version, forKey: "lastSeenVersion") } else if seen != Self.version { showWhatsNew = true }
    }

    func dismissWhatsNew() {
        showWhatsNew = false
        UserDefaults.standard.set(Self.version, forKey: "lastSeenVersion")
    }

    /// At most every 6 hours, unless turned off.
    func checkIfDue(enabled: Bool) {
        guard enabled, !checking else { return }
        if let t = lastChecked, Date().timeIntervalSince(t) < 6 * 3600 { return }
        Task { await check() }
    }

    func check() async {
        guard !checking else { return }
        checking = true; failed = false
        defer { checking = false }
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 20
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let tag = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["tag_name"] as? String
        else { failed = true; return }
        latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        lastChecked = Date()
        UserDefaults.standard.set(lastChecked, forKey: "lastUpdateCheck")
    }

    /// Numeric dotted compare; "0.10.0" is newer than "0.9.2". Anything unparsable is never newer.
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let p = { (s: String) in s.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? -1 } }
        let x = p(a), y = p(b)
        guard !x.contains(-1), !y.contains(-1) else { return false }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// Installed with Homebrew: brew owns the app, so the update goes through brew.
    nonisolated static var viaHomebrew: Bool {
        ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"].contains { root in
            ["anchor", "claude-anchor"].contains { FileManager.default.fileExists(atPath: root + "/" + $0) }
        }
    }

    /// Opens Terminal on the update command, so its progress and any error stay visible. The installer
    /// downloads the release, checks its checksum and relaunches the app.
    func install() {
        let cmd = Self.viaHomebrew
            ? "{ brew trust sumithsb/tap 2>/dev/null; true; } && brew update && { brew upgrade --cask sumithsb/tap/anchor || brew install --cask --force sumithsb/tap/anchor; } && open -a Anchor"
            : "curl -fsSL https://raw.githubusercontent.com/\(Self.repo)/main/install.sh | bash"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("anchor-update.command")
        let script = "#!/bin/bash\necho 'Updating Anchor…'\n\(cmd)\necho\nread -n 1 -s -r -p 'Done. Press any key to close.'\n"
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            NSWorkspace.shared.open(file)
        } catch {
            NSWorkspace.shared.open(Self.releasesURL)
        }
    }

    nonisolated static func selfTest() {
        assert(isNewer("0.8.0", than: "0.7.0") && isNewer("0.10.0", than: "0.9.2") && isNewer("1.0", than: "0.99.9"))
        assert(!isNewer("0.7.0", than: "0.7.0") && !isNewer("0.7", than: "0.7.0") && !isNewer("0.6.9", than: "0.7.0"))
        assert(!isNewer("dev", than: "0.7.0") && !isNewer("0.8.0", than: "dev"), "unparsable is never newer")
        assert(isNewer("0.8.0-beta", than: "0.7.0"), "suffix after the number is ignored")
        print("Updater selfTest OK")
    }

    nonisolated static var arch: String {
        var s = utsname(); uname(&s)
        return withUnsafeBytes(of: &s.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } == "arm64" ? "Apple silicon" : "Intel"
    }
}

extension AppModel {
    /// Plain text for bug reports. Counts and states only: no names, emails, paths or tokens.
    var diagnostics: String {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let zshrc = (try? String(contentsOfFile: Paths.home + "/.zshrc", encoding: .utf8)) ?? ""
        let lines = [
            "Anchor \(Updater.version) (build \(Updater.build)), \(Updater.arch)",
            "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "Installed with Homebrew: \(Updater.viaHomebrew ? "yes" : "no")",
            "Claude Code found: \(cliInstalled ? "yes" : "no"); Codex found: \(codexInstalled ? "yes" : "no")",
            "Claude accounts: \(accounts.filter { !$0.pending }.count) signed in of \(accounts.count); rules: \(config.rules.count)",
            "Codex accounts: \(codexAccounts.filter { !$0.pending }.count) signed in of \(codexAccounts.count); rules: \(config.codexRules.count)",
            "Shell hook in ~/.zshrc: \(zshrc.contains("anchor.zsh") ? "yes" : "no")",
            "Editors: \(config.editorIntegration == true ? "on" : "off"); refresh: \(config.refreshSeconds == 0 ? "manual" : "\(config.refreshSeconds) s")",
            "Limits: \(limits.values.filter { $0.error != nil }.count) with errors, \(limits.values.filter { $0.stale }.count) cached",
        ]
        return lines.joined(separator: "\n")
    }
}

enum Appearance {
    /// nil follows the system.
    @MainActor static func apply(_ theme: String?) {
        guard NSApp != nil else { return }
        let want: NSAppearance? = theme == "light" ? NSAppearance(named: .aqua) : theme == "dark" ? NSAppearance(named: .darkAqua) : nil
        if NSApp.appearance?.name != want?.name { NSApp.appearance = want }
    }
}
