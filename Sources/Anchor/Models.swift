import Foundation
import Observation

// Shared contract. Store.swift, Limits.swift, Usage.swift and the views extend these types.

enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path
    static let primaryDir = home + "/.claude"            // account that never sets CLAUDE_CONFIG_DIR
    static let anchor = home + "/.claude-anchor"
    static let accounts = anchor + "/accounts"
    static let config = anchor + "/config.json"
    static let routes = anchor + "/routes"                // read by shell/anchor.zsh
    static let usage = anchor + "/usage.json"
    static let codexPrimaryDir = home + "/.codex"        // Codex account that never sets CODEX_HOME
    static let codexAccounts = anchor + "/codex-accounts"
    static let codexRoutes = anchor + "/codex-routes"     // read by shell/anchor.zsh
}

enum Tool: String, Codable, CaseIterable { case claude, codex }

/// International Code of Signals letters used as account identity.
enum SignalFlag: String, Codable, CaseIterable, Identifiable {
    case a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t, u, v, w, x, y, z
    var id: String { rawValue }
    var letter: String { rawValue.uppercased() }
}

struct Account: Codable, Identifiable, Hashable {
    var id: String            // slug, stable
    var name: String
    var flag: SignalFlag
    var dir: String           // absolute config dir; == Paths.primaryDir for the primary account
    var email: String?
    var plan: String?         // e.g. "pro", "max"
    var pending: Bool = false // created, sign-in not finished
    var tool: Tool?           // optional so older config.json still decodes; nil means Claude
    var accountID: String?    // ChatGPT account id, Codex only (one email can have several workspaces)

    var kind: Tool { tool ?? .claude }
    var isPrimary: Bool { dir == Paths.primaryDir || dir == Paths.codexPrimaryDir }
    /// Value for CLAUDE_CONFIG_DIR, nil for primary (setting it would change the keychain service name).
    var configDirEnv: String? { isPrimary ? nil : dir }
}

struct Rule: Codable, Identifiable, Hashable {
    var path: String          // absolute folder prefix, no trailing slash
    var accountID: String
    var allowOverflow: Bool = false
    var id: String { path }
}

struct Config: Codable {
    var accounts: [Account] = []
    var rules: [Rule] = []
    var defaultID: String = "primary"
    var overflowThreshold: Double = 90   // percent
    var autoOverflow: Bool = true
    var bell: Bool = false
    var editorIntegration: Bool?              // optional so older config.json still decodes
    var removedNames: [String: String] = [:]  // accountID -> name, for usage history of removed accounts
    var refreshSeconds: Int = 300             // limits refresh interval; 0 = manual only
    var notifyFresh: Bool = true              // notify when another account's 5h window resets and is unused
    var floatingButton: Bool = true          // draggable always-on-top button
    var floatingSnap: Bool = true             // settle against the nearest screen edge after a drag
    var floatingFade: Bool = false            // dim after a few idle seconds
    var floatingAllSpaces: Bool = true        // show on every Space and over full-screen apps
    var floatingX: Double?                    // last position, screen points (bottom-left origin)
    var floatingY: Double?
    var showAPIPrices: Bool?                  // nil: only when an account pays per token (no subscription plan)
    // Codex lives in its own keys so older readers, which only know the Claude lists, never see it.
    var codexAccounts: [Account] = []
    var codexRules: [Rule] = []
    var codexDefaultID: String = "codex"
    var codexEditorIntegration: Bool?         // VS Code's Codex extension follows the Codex default; off unless opted in
    var codexPrimaryRemoved: Bool?            // the ~/.codex account was removed: never adopt it again
    // Appearance and updates. Optional so older files decode and older readers ignore them.
    var accent: String?                       // AccentChoice raw value or "#RRGGBB"; nil follows the system
    var theme: String?                        // "light" | "dark"; nil follows the system
    var showHarbor: Bool?                     // harbor scene on the menu; off unless turned on
    var checkUpdates: Bool?                   // daily check for a newer release; on unless turned off
}

extension Config {
    /// Tolerant of missing keys (hand-edited or older files); `accounts` must exist or the file is treated as corrupt.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try c.decode([Account].self, forKey: .accounts)
        rules = try c.decodeIfPresent([Rule].self, forKey: .rules) ?? []
        defaultID = try c.decodeIfPresent(String.self, forKey: .defaultID) ?? "primary"
        overflowThreshold = try c.decodeIfPresent(Double.self, forKey: .overflowThreshold) ?? 90
        autoOverflow = try c.decodeIfPresent(Bool.self, forKey: .autoOverflow) ?? true
        bell = try c.decodeIfPresent(Bool.self, forKey: .bell) ?? false
        editorIntegration = try c.decodeIfPresent(Bool.self, forKey: .editorIntegration)
        removedNames = try c.decodeIfPresent([String: String].self, forKey: .removedNames) ?? [:]
        refreshSeconds = try c.decodeIfPresent(Int.self, forKey: .refreshSeconds) ?? 300
        notifyFresh = try c.decodeIfPresent(Bool.self, forKey: .notifyFresh) ?? true
        floatingButton = try c.decodeIfPresent(Bool.self, forKey: .floatingButton) ?? true
        floatingSnap = try c.decodeIfPresent(Bool.self, forKey: .floatingSnap) ?? true
        floatingFade = try c.decodeIfPresent(Bool.self, forKey: .floatingFade) ?? false
        floatingAllSpaces = try c.decodeIfPresent(Bool.self, forKey: .floatingAllSpaces) ?? true
        floatingX = try c.decodeIfPresent(Double.self, forKey: .floatingX)
        floatingY = try c.decodeIfPresent(Double.self, forKey: .floatingY)
        showAPIPrices = try c.decodeIfPresent(Bool.self, forKey: .showAPIPrices)
        // The list decides the tool; a hand-edited entry without "tool" must never pass for a Claude account.
        codexAccounts = (try c.decodeIfPresent([Account].self, forKey: .codexAccounts) ?? []).map { var a = $0; a.tool = .codex; return a }
        codexRules = try c.decodeIfPresent([Rule].self, forKey: .codexRules) ?? []
        codexDefaultID = try c.decodeIfPresent(String.self, forKey: .codexDefaultID) ?? "codex"
        codexEditorIntegration = try c.decodeIfPresent(Bool.self, forKey: .codexEditorIntegration)
        codexPrimaryRemoved = try c.decodeIfPresent(Bool.self, forKey: .codexPrimaryRemoved)
        accent = try c.decodeIfPresent(String.self, forKey: .accent)
        theme = try c.decodeIfPresent(String.self, forKey: .theme)
        showHarbor = try c.decodeIfPresent(Bool.self, forKey: .showHarbor)
        checkUpdates = try c.decodeIfPresent(Bool.self, forKey: .checkUpdates)
    }

    func accounts(_ t: Tool) -> [Account] { t == .claude ? accounts : codexAccounts }
    func rules(_ t: Tool) -> [Rule] { t == .claude ? rules : codexRules }
    func defaultID(_ t: Tool) -> String { t == .claude ? defaultID : codexDefaultID }
    mutating func setAccounts(_ v: [Account], _ t: Tool) { if t == .claude { accounts = v } else { codexAccounts = v } }
    mutating func setRules(_ v: [Rule], _ t: Tool) { if t == .claude { rules = v } else { codexRules = v } }
    mutating func setDefaultID(_ v: String, _ t: Tool) { if t == .claude { defaultID = v } else { codexDefaultID = v } }
}

struct LimitWindow: Codable, Hashable {
    var percent: Double       // 0...100
    var resetsAt: Date?
}

struct Limits: Codable, Hashable {
    var fiveHour: LimitWindow?
    var weekly: LimitWindow?
    var fetchedAt: Date
    var stale: Bool = false   // came from cachedUsageUtilization, not a live fetch
    var error: String?        // user-facing, e.g. "Work's sign-in expired. Sign in again."
    var needsSignIn = false   // error is an expired sign-in, so offer "Sign in again"
    var note: String?         // soft warning shown under the bars, e.g. offline
    var longTitle: String?    // the second window when it isn't weekly, e.g. "30-day" (Codex free plan)

    /// A full, unused 5h window is available: fetched live and OK, and nothing has been counted in it
    /// (utilization under 1%, or no active 5h window reported while the weekly figure is present).
    var isFresh: Bool {
        guard error == nil, !stale else { return false }
        if let f = fiveHour { return f.percent < 1 }
        return weekly != nil
    }
}

enum GroupBy: String, CaseIterable, Identifiable {
    case account = "Account", project = "Project", model = "Model"
    var id: String { rawValue }
}

struct UsageRow: Identifiable, Hashable {
    var id: String            // group key (accountID / cwd / model)
    var label: String         // display: account name, "~/code/website", "Opus 5.5"
    var accountID: String?    // set when grouping by account (for the flag)
    var tokens: Int           // input + output + cache read + cache write
    var outputTokens: Int
    var cost: Double          // estimated USD
}

/// The newest conversation across accounts. `editor`: it ran in VS Code or Cursor, not the terminal.
typealias LastSession = (cwd: String, accountID: String, file: String?, editor: Bool)

@Observable @MainActor
final class AppModel {
    var config = Config() { didSet { AccentStore.value = config.accent; Appearance.apply(config.theme) } }
    var limits: [String: Limits] = [:]      // accountID -> latest
    var usageRows: [UsageRow] = []
    var groupBy: GroupBy = .account { didSet { refreshRows() } }
    var rangeDays: Int = 7 { didSet { refreshRows() } }
    var lastSession: LastSession?
    var overflowSuggestion: String?          // account id to continue the last conversation on
    var banner: String?                      // last overflow / error message shown in popover
    var signingIn: Set<String> = []          // accounts with a browser sign-in in progress
    var cliInstalled = true                  // Claude Code CLI found; rechecked each time the popover opens
    var codexInstalled = true                // Codex CLI found (same recheck)
    var live = true                          // false for snapshot models: never touch real files
    var saveBlocked = false                  // config.json exists but couldn't be backed up; don't overwrite it
    var isRefreshing = false                 // a limits refresh is in flight (drives the refresh button spinner)
    var lastRefreshed: Date?                 // when limits were last fetched successfully
    var freshNotified: Set<String> = []      // accounts already announced as fresh (so we notify once per reset)
    var removalRequest: String?              // account picked for removal in the menu; Settings > Accounts asks to confirm

    let usage = UsageIndex()

    var accounts: [Account] { config.accounts }       // Claude only; see codexAccounts
    var codexAccounts: [Account] { config.codexAccounts }
    var active: Account? { config.accounts.first { $0.id == config.defaultID } ?? config.accounts.first }
    var activeCodex: Account? { config.codexAccounts.first { $0.id == config.codexDefaultID } ?? config.codexAccounts.first }
    func account(_ id: String) -> Account? { config.accounts.first { $0.id == id } ?? config.codexAccounts.first { $0.id == id } }

    /// Dollar estimates mean something only at API rates; on a subscription they read like a bill nobody pays.
    var showsAPIPrices: Bool { config.showAPIPrices ?? accounts.contains { !$0.pending && $0.plan == nil } }

    func refreshRows() {
        usageRows = usage.rows(by: groupBy, days: rangeDays, accounts: config.accounts + config.codexAccounts)
        lastSession = usage.lastSession
    }
}
