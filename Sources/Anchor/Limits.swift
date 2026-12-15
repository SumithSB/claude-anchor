import Foundation
import CryptoKit
import UserNotifications
import os

private let log = Logger(subsystem: "dev.claude-anchor", category: "limits")

extension AppModel {
    /// Keychain service Claude Code uses for this config dir.
    nonisolated static func keychainService(for account: Account) -> String {
        guard let d = account.configDirEnv else { return "Claude Code-credentials" }
        let h = SHA256.hash(data: Data(d.precomposedStringWithCanonicalMapping.utf8))
        return "Claude Code-credentials-" + String(h.map { String(format: "%02x", $0) }.joined().prefix(8))
    }

    nonisolated static func parseDate(_ s: String) -> Date? {
        var s = s
        if let dot = s.firstIndex(of: ".") {   // drop fraction; 6-digit micros break the formatter
            let end = s[dot...].firstIndex { "+-Z".contains($0) } ?? s.endIndex
            s.removeSubrange(dot..<end)
        }
        return ISO8601DateFormatter().date(from: s)
    }

    nonisolated static func parseLimits(_ d: [String: Any], fetchedAt: Date, stale: Bool) -> Limits {
        func win(_ k: String) -> LimitWindow? {
            guard let w = d[k] as? [String: Any], let u = (w["utilization"] as? NSNumber)?.doubleValue else { return nil }
            return LimitWindow(percent: u, resetsAt: (w["resets_at"] as? String).flatMap(parseDate))
        }
        let weekly = win("seven_day")
        // No 5h entry beside a weekly one means no window is running (long idle): nothing used yet, not unknown.
        let five = win("five_hour") ?? weekly.map { _ in LimitWindow(percent: 0, resetsAt: nil) }
        return Limits(fiveHour: five, weekly: weekly, fetchedAt: fetchedAt, stale: stale)
    }

    /// Why a usage check failed. Picks the wording only.
    enum Failure { case offline, rateLimited, server }

    /// The newest reading that has numbers. Readings dated in the future are ignored (clock skew).
    nonisolated static func newest(_ ls: [Limits?], now: Date) -> Limits? {
        ls.compactMap { $0 }.filter { ($0.fiveHour != nil || $0.weekly != nil) && $0.fetchedAt <= now }
            .max { $0.fetchedAt < $1.fetchedAt }
    }

    /// One missed check (a 429 because Claude Code polls the same endpoint, or a network blip) isn't worth a
    /// warning: the newest reading on hand, ours or the CLI's cache, stands as it is until it's 10 minutes old.
    /// Its own fetchedAt is kept so the age keeps counting.
    nonisolated static func keptQuietly(_ ls: [Limits?], now: Date) -> Limits? {
        guard var l = newest(ls, now: now), now.timeIntervalSince(l.fetchedAt) < 600 else { return nil }
        l = aged(l, now: now)
        l.stale = false; l.error = nil; l.note = nil; l.needsSignIn = false
        return l
    }

    /// Retry-After as seconds or an HTTP date; 5 min when absent or unreadable, clamped to 5 min...1 h.
    /// Anthropic sends `Retry-After: 0` with its 429s, yet asking again within 5 minutes is refused again.
    nonisolated static func retryDelay(_ header: String?, now: Date) -> TimeInterval {
        var d = 300.0
        if let h = header?.trimmingCharacters(in: .whitespaces) {
            if let s = Double(h) { d = s }
            else {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
                f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                if let at = f.date(from: h) { d = at.timeIntervalSince(now) }
            }
        }
        return min(3600, max(300, d))
    }

    /// Per account and token: a new sign-in gets a new token, so it isn't held back by the old login's 429.
    /// Only a short hash of the token is kept. Read from nonisolated tasks, hence the lock.
    nonisolated static let retryAfter = OSAllocatedUnfairLock(initialState: [String: Date]())

    nonisolated static func retryKey(_ a: Account, token: String) -> String {
        a.id + "|" + SHA256.hash(data: Data(token.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// No cache (a stale answer after wake is worse than none), and wait for Wi-Fi instead of failing at once.
    nonisolated static let limitsSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = true
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 60
        return URLSession(configuration: c)
    }()

    /// Auto refreshes (window focus) wait 30 s after the last attempt, successful or not.
    nonisolated static func shouldAttempt(last: Date?, now: Date) -> Bool {
        last.map { now.timeIntervalSince($0) > 30 } ?? true
    }

    /// Old numbers whose window has since reset would overstate usage: a passed reset means nothing used yet.
    nonisolated static func aged(_ l: Limits, now: Date) -> Limits {
        func age(_ w: LimitWindow?) -> LimitWindow? {
            guard let w, let at = w.resetsAt, at <= now else { return w }
            return LimitWindow(percent: 0, resetsAt: nil)
        }
        var l = l
        l.fiveHour = age(l.fiveHour); l.weekly = age(l.weekly)
        return l
    }

    /// Live Codex limits: asks Codex's own app server (`account/rateLimits/read`), so Codex keeps owning its sign-in.
    /// Read-only, no turn is started. Nil on any failure (old Codex, signed out, offline, 20 s timeout).
    nonisolated static func codexLive(exe: String, home: String?) -> CodexLimitSnapshot? {
        let p = Process(), inp = Pipe(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = ["app-server"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
        env["CODEX_HOME"] = home
        p.environment = env
        p.standardInput = inp; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let kill = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: kill)
        defer { kill.cancel(); try? inp.fileHandleForWriting.close(); if p.isRunning { p.terminate() } }
        let req = [#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"anchor","version":"1"}}}"#,
                   #"{"jsonrpc":"2.0","method":"initialized"}"#,
                   #"{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read"}"#].joined(separator: "\n") + "\n"
        try? inp.fileHandleForWriting.write(contentsOf: Data(req.utf8))
        var buf = Data()
        while buf.count < 1 << 20, case let chunk = out.fileHandleForReading.availableData, !chunk.isEmpty {   // returns as data arrives; empty at EOF
            buf.append(chunk)
            while let nl = buf.firstIndex(of: 10) {
                let line = buf[buf.startIndex..<nl]; buf.removeSubrange(buf.startIndex...nl)
                guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], o["id"] as? Int == 2 else { continue }
                return codexLiveSnapshot(o, now: Date())
            }
        }
        return nil
    }

    /// The `account/rateLimits/read` response to a snapshot; nil for an error or no windows.
    nonisolated static func codexLiveSnapshot(_ o: [String: Any], now: Date) -> CodexLimitSnapshot? {
        guard let rl = (o["result"] as? [String: Any])?["rateLimits"] as? [String: Any] else { return nil }
        func win(_ k: String) -> CodexLimitSnapshot.Window? {
            guard let w = rl[k] as? [String: Any], let pct = (w["usedPercent"] as? NSNumber)?.doubleValue,
                  let mins = (w["windowDurationMins"] as? NSNumber)?.intValue else { return nil }
            return .init(percent: pct, minutes: mins, resetsAt: (w["resetsAt"] as? NSNumber)?.doubleValue ?? 0)
        }
        let s = CodexLimitSnapshot(primary: win("primary"), secondary: win("secondary"),
                                   plan: (rl["planType"] as? String).map { String($0.prefix(24)) }, at: now.timeIntervalSince1970)
        return s.primary == nil && s.secondary == nil ? nil : s
    }

    /// "30-day", "1-day", "8-hour" for a window that isn't weekly; nil for the weekly one.
    nonisolated static func windowTitle(minutes: Int) -> String? {
        minutes == 10080 ? nil : minutes % 1440 == 0 ? "\(minutes / 1440)-day" : "\(max(1, minutes / 60))-hour"
    }

    /// Codex limits from the newest snapshot (live read or rollout event). Windows map by length (300 min = 5h, 10080 = weekly).
    nonisolated static func codexLimits(_ s: CodexLimitSnapshot?, now: Date) -> Limits {
        guard let s else { return Limits(fiveHour: nil, weekly: nil, fetchedAt: now) }
        let ws = [s.primary, s.secondary].compactMap { $0 }.sorted { $0.minutes < $1.minutes }
        func win(_ w: CodexLimitSnapshot.Window?) -> LimitWindow? {
            w.map { LimitWindow(percent: $0.percent, resetsAt: Date(timeIntervalSince1970: $0.resetsAt)) }
        }
        var five = ws.first { $0.minutes == 300 }, week = ws.first { $0.minutes == 10080 }
        if five == nil && week == nil {   // other window lengths: the shorter is the 5h-style one
            if ws.count == 2 { five = ws[0]; week = ws[1] }
            else if let w = ws.first { if w.minutes <= 1440 { five = w } else { week = w } }
        }
        let at = Date(timeIntervalSince1970: s.at)
        var l = Limits(fiveHour: win(five), weekly: win(week), fetchedAt: at)
        l.longTitle = week.flatMap { windowTitle(minutes: $0.minutes) }
        if now.timeIntervalSince(at) > 5 * 3600 {
            let f = RelativeDateTimeFormatter(); f.unitsStyle = .full
            l.note = "From Codex's last run, \(f.localizedString(for: at, relativeTo: now))."
        }
        return aged(l, now: now)
    }

    nonisolated static func ago(_ t: Date, now: Date) -> String {
        let m = max(0, Int(now.timeIntervalSince(t))) / 60
        return m < 60 ? "\(m) min ago" : "\(m / 60) h ago"
    }

    /// No live numbers (offline, rate limited, token lapsed while the lid was shut, keychain not ready after wake):
    /// the newest numbers on hand, the last reading or the CLI's cache, are shown with a note rather than an
    /// error that empties the dial. Under 10 minutes old they show as they are; older ones are dimmed.
    /// Nil when there is nothing to show.
    nonisolated static func heldOver(previous: Limits?, cached: Limits?, name: String,
                                     expired: Bool, failure: Failure?, now: Date) -> Limits? {
        if let q = keptQuietly([previous, cached], now: now) { return q }
        guard var l = newest([previous, cached], now: now).map({ aged($0, now: now) }) else { return nil }
        l.stale = true; l.error = nil; l.needsSignIn = expired
        let from = "Showing usage from \(ago(l.fetchedAt, now: now))."
        l.note = expired ? "\(name)'s sign-in token expired. Usage updates the next time Claude Code runs on it."
            : now.timeIntervalSince(l.fetchedAt) > 6 * 3600 ? "\(name)'s limits are out of date."
            : failure == .rateLimited ? "Anthropic is limiting usage checks. \(from)"
            : failure == .server ? "Anthropic's usage service returned an error. \(from)"
            : failure == .offline ? "Couldn't reach Anthropic. \(from)" : nil
        return l
    }

    /// Live fetch with the CLI's own access token. Never refreshes it (that would rotate the refresh token).
    /// When Anthropic can't be reached, `previous` (or the CLI's cache) is returned marked stale with a note.
    nonisolated static func fetchLimits(_ a: Account, previous: Limits? = nil) async -> Limits {
        var now = Date()
        var expired = false
        var failure: Failure?
        let oauth = keychainJSON(service: keychainService(for: a))?["claudeAiOauth"] as? [String: Any]
        if let token = oauth?["accessToken"] as? String, let url = URL(string: "https://api.anthropic.com/api/oauth/usage") {
            let exp = (oauth?["expiresAt"] as? NSNumber)?.doubleValue ?? 0
            let key = retryKey(a, token: token)
            if exp / 1000 <= now.timeIntervalSince1970 {
                expired = true
            } else if let until = retryAfter.withLock({ $0[key] }), until > now {
                failure = .rateLimited          // still inside Anthropic's Retry-After: no request, manual refresh included
            } else {
                var req = URLRequest(url: url)
                req.timeoutInterval = 20
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
                req.setValue("claude-anchor", forHTTPHeaderField: "User-Agent")
                let answer = try? await limitsSession.data(for: req)
                now = Date()   // the wait can be a minute (longer across sleep); a cache written meanwhile isn't "in the future"
                if let (data, resp) = answer, let h = resp as? HTTPURLResponse {
                    if h.statusCode == 401 { expired = true }
                    else if h.statusCode == 200, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        let l = parseLimits(o, fetchedAt: now, stale: false)
                        if l.fiveHour != nil || l.weekly != nil { return l }
                        failure = .server       // 200 but not the shape we know
                    } else if h.statusCode == 429 {
                        failure = .rateLimited
                        let until = now.addingTimeInterval(retryDelay(h.value(forHTTPHeaderField: "Retry-After"), now: now))
                        retryAfter.withLock { $0[key] = until }
                    } else { failure = .server }   // 5xx or not JSON
                    if failure != nil { log.notice("usage check for \(a.id, privacy: .public): HTTP \(h.statusCode, privacy: .public)") }
                } else {
                    failure = .offline          // no response: offline, DNS, timeout
                    log.notice("usage check for \(a.id, privacy: .public): no response")
                }
            }
        }
        let cached = (claudeJSON(for: a)["cachedUsageUtilization"] as? [String: Any]).flatMap { c -> Limits? in
            guard let u = c["utilization"] as? [String: Any] else { return nil }
            let at = Date(timeIntervalSince1970: ((c["fetchedAtMs"] as? NSNumber)?.doubleValue ?? 0) / 1000)
            return parseLimits(u, fetchedAt: at, stale: true)
        }
        if let l = heldOver(previous: previous, cached: cached, name: a.name,
                            expired: expired, failure: failure, now: now) { return l }
        if let failure {
            let what = failure == .offline ? "Couldn't reach Anthropic. Check your connection"
                : failure == .rateLimited ? "Anthropic is limiting usage checks" : "Anthropic's usage service returned an error"
            return Limits(fiveHour: nil, weekly: nil, fetchedAt: now, stale: true,
                          error: failure == .offline ? "\(what); Anchor will try again shortly." : "\(what). Anchor will try again shortly.")
        }
        return Limits(fiveHour: nil, weekly: nil, fetchedAt: now, stale: true,
                      error: expired ? "\(a.name)'s sign-in expired. Sign in again." : "Couldn't read \(a.name)'s limits.",
                      needsSignIn: expired)
    }

    nonisolated static func selfTest() {
        let now = Date()
        let live = Limits(fiveHour: LimitWindow(percent: 40, resetsAt: nil), weekly: nil, fetchedAt: now.addingTimeInterval(-300))
        assert(keptQuietly([live], now: now)?.stale == false, "recent live numbers are kept as is")
        assert(keptQuietly([live], now: now.addingTimeInterval(400)) == nil, "10 minutes old: say so")
        var cached = live; cached.stale = true
        let kept = keptQuietly([cached], now: now)
        assert(kept?.stale == false && kept?.note == nil && kept?.fetchedAt == live.fetchedAt, "age decides, not where it came from; fetchedAt stays")
        var failed = live; failed.error = "x"; failed.stale = true; failed.needsSignIn = true
        let fromErr = keptQuietly([failed, nil], now: now)
        assert(fromErr?.error == nil && fromErr?.stale == false && fromErr?.needsSignIn == false, "a recent reading wins over an old error on it")
        let empty = Limits(fiveHour: nil, weekly: nil, fetchedAt: now)
        assert(keptQuietly([empty, nil], now: now) == nil)
        let future = Limits(fiveHour: LimitWindow(percent: 9, resetsAt: nil), weekly: nil, fetchedAt: now.addingTimeInterval(500))
        assert(keptQuietly([future], now: now) == nil && newest([future, live], now: now)?.fiveHour?.percent == 40, "future dates are ignored")
        let m1 = Limits(fiveHour: LimitWindow(percent: 77, resetsAt: nil), weekly: nil, fetchedAt: now.addingTimeInterval(-60), stale: true)
        var oldErr = live; oldErr.stale = true; oldErr.error = "x"
        let q1 = heldOver(previous: oldErr, cached: m1, name: "W", expired: false, failure: .offline, now: now)
        assert(q1?.fiveHour?.percent == 77 && q1?.stale == false && q1?.note == nil, "a 1 min old cache shows quietly, even over a stale previous")
        let eleven = Limits(fiveHour: LimitWindow(percent: 30, resetsAt: nil), weekly: nil, fetchedAt: now.addingTimeInterval(-660))
        let notes: [(Failure, String)] = [(.rateLimited, "Anthropic is limiting usage checks. Showing usage from 11 min ago."),
            (.server, "Anthropic's usage service returned an error. Showing usage from 11 min ago."),
            (.offline, "Couldn't reach Anthropic. Showing usage from 11 min ago.")]
        for (f, text) in notes {
            let d = heldOver(previous: eleven, cached: nil, name: "W", expired: false, failure: f, now: now)
            assert(d?.stale == true && d?.note == text && d?.error == nil, "11 min old: dimmed with the failure's text")
        }
        let noFailure: Failure? = nil
        assert(heldOver(previous: eleven, cached: nil, name: "W", expired: false, failure: noFailure, now: now)?.note == nil)
        let d10: TimeInterval = 10, d90: TimeInterval = 90
        assert(retryDelay("120", now: now) == 300 && retryDelay("600", now: now) == 600 && retryDelay(nil, now: now) == 300 && retryDelay("junk", now: now) == 300)
        assert(retryDelay("0", now: now) == 300 && retryDelay("99999", now: now) == 3600, "retry-after is clamped to 5 min...1 h")
        let httpDate = "Sun, 06 Nov 1994 08:49:37 GMT"
        let at = DateFormatter(); at.locale = Locale(identifier: "en_US_POSIX"); at.timeZone = TimeZone(identifier: "GMT"); at.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let base = at.date(from: "1994-11-06 08:48:07")!
        assert(retryDelay(httpDate, now: base.addingTimeInterval(-d90 * 4)) == d90 * 5, "HTTP date form")
        assert(retryDelay(httpDate, now: now) == 300, "a date in the past still waits 5 min")
        let tok = Account(id: "t1", name: "T", flag: .w, dir: "/x")
        assert(retryKey(tok, token: "a") != retryKey(tok, token: "b") && !retryKey(tok, token: "a").contains("a|a"), "a new token has its own key")
        assert(shouldAttempt(last: nil, now: now) && !shouldAttempt(last: now.addingTimeInterval(-d10), now: now)
               && shouldAttempt(last: now.addingTimeInterval(-31), now: now), "30 s attempt throttle")
        let old = Limits(fiveHour: LimitWindow(percent: 56, resetsAt: now.addingTimeInterval(-60)),
                         weekly: LimitWindow(percent: 23, resetsAt: now.addingTimeInterval(3600)), fetchedAt: now, stale: true)
        let ag = aged(old, now: now)
        assert(ag.fiveHour == LimitWindow(percent: 0, resetsAt: nil) && ag.weekly == old.weekly, "a passed reset reads as unused")
        let idle = parseLimits(["seven_day": ["utilization": 12]], fetchedAt: now, stale: false)
        assert(idle.fiveHour == LimitWindow(percent: 0, resetsAt: nil) && idle.isFresh, "no 5h window running reads as unused")
        let hours = live.fetchedAt.addingTimeInterval(3 * 3600)
        let off = heldOver(previous: live, cached: nil, name: "W", expired: false, failure: .offline, now: hours)
        assert(off?.fiveHour?.percent == 40 && off?.stale == true && off?.note == "Couldn't reach Anthropic. Showing usage from 3 h ago.", "hours offline keeps the dial")
        let gone = Limits(fiveHour: nil, weekly: nil, fetchedAt: hours, stale: true, error: "x")
        var oldCache = old; oldCache.fetchedAt = now.addingTimeInterval(-700)
        let fromCache = heldOver(previous: gone, cached: oldCache, name: "W", expired: true, failure: nil, now: now)
        assert(fromCache?.weekly?.percent == 23 && fromCache?.error == nil && fromCache?.needsSignIn == true,
               "an earlier error doesn't hide the cache, and a lapsed token keeps the numbers")
        let newer = heldOver(previous: live, cached: old, name: "W", expired: false, failure: .offline, now: now)
        assert(newer?.fiveHour?.percent == 0, "the newer of last reading and cache wins (cache here, aged)")
        assert(heldOver(previous: old, cached: nil, name: "W", expired: false, failure: .offline,
                        now: now.addingTimeInterval(7 * 3600))?.note == "W's limits are out of date.")
        assert(heldOver(previous: gone, cached: nil, name: "W", expired: false, failure: .offline, now: now) == nil)
        // A temp dir hashes to a keychain service that doesn't exist, so only the file decides here.
        let tmp = NSTemporaryDirectory() + "anchor-signout-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let t = Account(id: "t", name: "T", flag: .w, dir: tmp)
        assert(signedOut(t), "no file, no keychain item: signed out")
        FileManager.default.createFile(atPath: tmp + "/.claude.json", contents: Data(#"{"oauthAccount":{"emailAdd"#.utf8))
        assert(!signedOut(t), "a file caught mid-write is not a sign-out")
        FileManager.default.createFile(atPath: tmp + "/.claude.json", contents: Data(#"{"numStartups":3}"#.utf8))
        assert(signedOut(t), "a clean file without an account is")
        var c = Config()
        c.defaultID = "d"
        c.rules = [Rule(path: "/w", accountID: "a"), Rule(path: "/w/x", accountID: "b", allowOverflow: true)]
        assert(routedAccount(cwd: "/elsewhere", config: c, limits: [:], tool: .claude) == "d")
        assert(routedAccount(cwd: "/w/y", config: c, limits: [:], tool: .claude) == "a", "rule wins over the default")
        assert(routedAccount(cwd: "/wx", config: c, limits: [:], tool: .claude) == "d", "prefix match is per folder")
        assert(routedAccount(cwd: "/w/x/z", config: c, limits: [:], tool: .claude) == "b", "longest rule wins")
        let hot = ["b": Limits(fiveHour: LimitWindow(percent: 95, resetsAt: nil), weekly: nil, fetchedAt: now)]
        assert(routedAccount(cwd: "/w/x", config: c, limits: hot, tool: .claude) == "d", "overflow rule follows the default when hot")
        // Mixed config: each tool's routes hold only its own rules and default.
        var m = Config()
        m.accounts = [Account(id: "primary", name: "P", flag: .a, dir: Paths.primaryDir), Account(id: "work", name: "W", flag: .b, dir: "/x/work")]
        m.codexAccounts = [Account(id: "codex", name: "C", flag: .c, dir: Paths.codexPrimaryDir, tool: .codex),
                           Account(id: "cx2", name: "C2", flag: .d, dir: "/x/cx2", tool: .codex)]
        m.rules = [Rule(path: "/w", accountID: "work")]
        m.codexRules = [Rule(path: "/c", accountID: "codex"), Rule(path: "/c/d", accountID: "cx2")]
        m.defaultID = "work"; m.codexDefaultID = "cx2"
        assert(routesText(config: m, limits: [:], tool: .claude) == "# generated by Claude Anchor — edit in the app\n/w\t/x/work\ndefault\t/x/work\n")
        assert(routesText(config: m, limits: [:], tool: .codex) == "# generated by Claude Anchor — edit in the app\n/c/d\t/x/cx2\n/c\t-\ndefault\t/x/cx2\n",
               "codex routes: own rules, primary renders -")
        assert(routedAccount(cwd: "/c/q", config: m, limits: [:], tool: .codex) == "codex" && routedAccount(cwd: "/c/q", config: m, limits: [:], tool: .claude) == "work")
        // A 0.6 config.json has no codex keys.
        let v06 = #"{"accounts":[{"id":"primary","name":"P","flag":"a","dir":"/h/.claude","pending":false}],"rules":[{"path":"/w","accountID":"primary","allowOverflow":false}],"defaultID":"primary"}"#
        let oc = try! JSONDecoder().decode(Config.self, from: Data(v06.utf8))
        assert(oc.codexAccounts.isEmpty && oc.codexRules.isEmpty && oc.codexDefaultID == "codex" && oc.accounts.count == 1 && oc.accounts[0].kind == .claude)
        // codexAuth: hand-built JWT, never verified.
        func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
        let jwt = b64(#"{"alg":"none"}"#) + "." + b64(#"{"email":"a@b.co","https://api.openai.com/auth":{"chatgpt_plan_type":"plus","chatgpt_account_id":"acc-claim"}}"#) + ".sig"
        let cd = NSTemporaryDirectory() + "anchor-codex-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: cd, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: cd) }
        assert(codexAuth(dir: cd) == nil, "no auth.json: not signed in")
        FileManager.default.createFile(atPath: cd + "/auth.json", contents: Data(#"{"tokens":{"id_token":"\#(jwt)","account_id":"acc-1","access_token":"x","refresh_token":"y"}}"#.utf8))
        var ca = codexAuth(dir: cd)
        assert(ca?.email == "a@b.co" && ca?.plan == "plus" && ca?.accountID == "acc-1")
        FileManager.default.createFile(atPath: cd + "/auth.json", contents: Data(#"{"tokens":{"id_token":"\#(jwt)"}}"#.utf8))
        assert(codexAuth(dir: cd)?.accountID == "acc-claim", "account id falls back to the auth claim")
        FileManager.default.createFile(atPath: cd + "/auth.json", contents: Data(#"{"OPENAI_API_KEY":"sk-x","tokens":null}"#.utf8))
        ca = codexAuth(dir: cd)
        assert(ca != nil && ca?.email == nil && ca?.accountID == nil, "API-key login: signed in, no identity")
        FileManager.default.createFile(atPath: cd + "/real.json", contents: Data(#"{"tokens":{"id_token":"\#(jwt)"}}"#.utf8))
        try? FileManager.default.removeItem(atPath: cd + "/auth.json")
        try? FileManager.default.createSymbolicLink(atPath: cd + "/auth.json", withDestinationPath: cd + "/real.json")
        assert(codexAuth(dir: cd) == nil, "a symlinked auth.json is treated as absent")
        try? FileManager.default.removeItem(atPath: cd + "/auth.json")
        FileManager.default.createFile(atPath: cd + "/auth.json", contents: Data(#"{"OPENAI_API_KEY":"k"}"#.utf8) + Data(repeating: 0x20, count: 70_000))
        assert(codexAuth(dir: cd) == nil, "over 64 KB is refused")
        // Codex snapshot: mapped by window length, a passed reset reads 0%, old data says so.
        func snap(_ at: Date, _ p: Double, _ pm: Int, _ s: Double, _ sm: Int, reset: Date) -> CodexLimitSnapshot {
            .init(primary: .init(percent: p, minutes: pm, resetsAt: reset.timeIntervalSince1970),
                  secondary: .init(percent: s, minutes: sm, resetsAt: now.addingTimeInterval(3600).timeIntervalSince1970), plan: "plus", at: at.timeIntervalSince1970)
        }
        let cl = codexLimits(snap(now, 56, 300, 23, 10080, reset: now.addingTimeInterval(-60)), now: now)
        assert(cl.fiveHour == LimitWindow(percent: 0, resetsAt: nil) && cl.weekly?.percent == 23 && cl.note == nil && cl.error == nil, "past reset reads 0%")
        let swapped = codexLimits(snap(now, 10, 10080, 70, 300, reset: now.addingTimeInterval(3600)), now: now)
        assert(swapped.fiveHour?.percent == 70 && swapped.weekly?.percent == 10, "mapped by window length, not order")
        assert(codexLimits(snap(now, 1, 60, 2, 1000, reset: now.addingTimeInterval(60)), now: now).fiveHour?.percent == 1, "other lengths: shorter is the 5h one")
        assert(codexLimits(snap(now.addingTimeInterval(-6 * 3600), 5, 300, 6, 10080, reset: now.addingTimeInterval(60)), now: now).note?.hasPrefix("From Codex's last run, ") == true)
        // Live read: the free plan's single 30-day window lands in the long slot with its own title.
        let liveJSON = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":12,"windowDurationMins":43200,"resetsAt":1799687599},"secondary":null,"planType":"free"}}}"#
        let lo = try! JSONSerialization.jsonObject(with: Data(liveJSON.utf8)) as! [String: Any]
        let ls = codexLiveSnapshot(lo, now: now)
        assert(ls?.primary?.minutes == 43200 && ls?.plan == "free" && ls?.at == now.timeIntervalSince1970)
        let ll = codexLimits(ls, now: now)
        assert(ll.fiveHour == nil && ll.weekly?.percent == 12 && ll.longTitle == "30-day" && ll.note == nil, "free plan: one 30-day window")
        assert(codexLiveSnapshot(["id": 2, "error": ["message": "x"]], now: now) == nil)
        assert(windowTitle(minutes: 10080) == nil && windowTitle(minutes: 1440) == "1-day" && windowTitle(minutes: 480) == "8-hour")
        assert(codexLimits(snap(now, 56, 300, 23, 10080, reset: now.addingTimeInterval(60)), now: now).longTitle == nil)
        let none = codexLimits(nil, now: now)
        assert(none.fiveHour == nil && none.weekly == nil && none.error == nil)
        print("Limits selfTest OK")
    }

    /// One refresh at a time. A call that lands mid-refresh returns at once and the running one goes round again,
    /// so a sign-in that just finished (new account or the same one) isn't missed.
    func refreshLimits() async {
        guard !LimitsRuntime.running else { LimitsRuntime.again = true; return }
        LimitsRuntime.running = true
        defer { LimitsRuntime.running = false }
        repeat {
            LimitsRuntime.again = false
            await refreshOnce()
        } while LimitsRuntime.again
    }

    private func refreshOnce() async {
        LimitsRuntime.lastAttempt = Date()
        let list = accounts.filter { !$0.pending }.map { ($0, limits[$0.id]) }
        let before = limits
        let started = Date()
        let results = await withTaskGroup(of: (String, Limits).self) { g -> [String: Limits] in
            for (a, prev) in list { g.addTask { (a.id, await Self.fetchLimits(a, previous: prev)) } }
            var r: [String: Limits] = [:]
            for await (id, l) in g { r[id] = l }
            return r
        }
        AnchorRuntime.limitsAttempted = true
        // An account removed while its check ran must not come back.
        for (id, l) in results where accounts.contains(where: { $0.id == id && !$0.pending }) { limits[id] = l }
        // Codex: Codex's own app server for live numbers (at most every 5 min per account), else the newest rollout
        // event. Never the Anthropic endpoint or the Keychain.
        let now = Date()
        for a in codexAccounts where !a.pending {
            let due = now.timeIntervalSince(CodexRuntime.liveAsked[a.id] ?? .distantPast) > 300
            if due { CodexRuntime.liveAsked[a.id] = now }
            let (signedIn, live) = await Task.detached { () -> (Bool, CodexLimitSnapshot?) in
                let exe = Self.codexPath()
                let signedIn = Self.codexAuth(dir: a.dir) != nil
                    || exe.map { Self.codexRun($0, ["login", "status"], home: a.configDirEnv) } == true
                return (signedIn, signedIn && due ? exe.flatMap { Self.codexLive(exe: $0, home: a.configDirEnv) } : nil)
            }.value
            guard codexAccounts.contains(where: { $0.id == a.id && !$0.pending }) else { continue }
            if let live { CodexRuntime.live[a.id] = live }
            let snap = [CodexRuntime.live[a.id], usage.codexLimits(for: a.id)].compactMap { $0 }.max { $0.at < $1.at }
            limits[a.id] = !signedIn
                ? Limits(fiveHour: nil, weekly: nil, fetchedAt: now, error: "\(a.name) isn't signed in to Codex.", needsSignIn: true)
                : Self.codexLimits(snap, now: now)
        }
        // A kept-over result still has its old fetchedAt; only a real fetch counts as "updated".
        if results.values.contains(where: { $0.error == nil && $0.fetchedAt >= started }) { lastRefreshed = Date() }
        // A cache reading adopted after a failed check is newer than lastRefreshed: don't call fresher numbers outdated.
        else if let t = results.values.filter({ $0.error == nil && ($0.fiveHour != nil || $0.weekly != nil) }).map(\.fetchedAt).max(),
                t > (lastRefreshed ?? .distantPast) { lastRefreshed = t }
        evaluateFresh(before: before)
        evaluateOverflow()
    }

    /// Manual refresh: limits and usage rows. Fire-and-forget; ignored while one is running.
    func refreshNow() {
        guard live, !isRefreshing else { return }   // snapshot models must never read real usage or call the API
        isRefreshing = true
        rescan()
        Task {
            await refreshLimits()
            isRefreshing = false
        }
    }

    /// Called when the popover opens.
    func refreshIfStale() {
        guard !isRefreshing else { return }
        guard Self.shouldAttempt(last: LimitsRuntime.lastAttempt, now: Date()) else { return }
        refreshNow()
    }

    var lastRefreshedText: String {
        if isRefreshing { return "Updating…" }
        guard let t = lastRefreshed else { return "Not updated yet" }
        let s = max(0, Int(Date().timeIntervalSince(t)))
        if s < 60 { return "Updated just now" }
        if s < 3600 { return "Updated \(s / 60) min ago" }
        return "Updated \(s / 3600) h ago"
    }

    /// True when the numbers on screen are old enough to distrust.
    var isOutdated: Bool {
        guard let t = lastRefreshed else { return AnchorRuntime.limitsAttempted }
        return Date().timeIntervalSince(t) > Double(max(600, 3 * config.refreshSeconds))
    }

    // MARK: fresh (full 5h window available)

    func isFresh(_ id: String) -> Bool { limits[id]?.isFresh == true }

    /// Signed-in accounts other than the default whose 5h window is unused, in config order.
    var freshAccounts: [Account] {
        accounts.filter { !$0.pending && $0.id != config.defaultID && limits[$0.id]?.isFresh == true }
    }

    /// The default account itself has a full, unused 5h window (it just reset).
    var activeIsFresh: Bool { active.map { isFresh($0.id) } ?? false }

    /// Short time until the 5h window resets ("22m", "1h 39m"); nil when no window is running.
    func resetCountdown(_ id: String) -> String? {
        guard let w = limits[id]?.fiveHour, let at = w.resetsAt else { return nil }
        let secs = at.timeIntervalSinceNow
        guard secs > 0 else { return nil }
        let mins = (Int(secs) + 59) / 60
        let h = mins / 60, m = mins % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }

    /// Notifies once when an account goes from used to fresh between refreshes.
    func evaluateFresh(before: [String: Limits]) {
        for a in accounts + codexAccounts where !a.pending {
            guard let l = limits[a.id] else { continue }
            if l.isFresh {
                let wasFresh = before[a.id]?.isFresh == true || freshNotified.contains(a.id)
                let seenBefore = before[a.id] != nil
                freshNotified.insert(a.id)
                guard !wasFresh, seenBefore, config.notifyFresh,
                      Bundle.main.bundleIdentifier != nil else { continue }
                let c = UNMutableNotificationContent()
                c.title = "Anchor"
                c.body = a.id == config.defaultID(a.kind) ? "\(a.name)'s 5-hour window reset. You're on a full window."
                                                  : "\(a.name)'s 5-hour window reset. Full window available."
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
            } else if l.error == nil, !l.stale {
                freshNotified.remove(a.id)   // a failed fetch must not re-arm the notice
            }
        }
        freshNotified = freshNotified.filter { id in account(id) != nil }
    }

    nonisolated static func peakUsage(_ l: Limits?) -> Double {
        max(l?.fiveHour?.percent ?? 0, l?.weekly?.percent ?? 0)
    }

    /// Accounts the last conversation could move to: fresh first, then least used, errors last.
    var continueTargets: [Account] {
        let from = lastSession?.accountID ?? config.defaultID
        return accounts.filter { !$0.pending && $0.id != from }.sorted { a, b in
            let la = limits[a.id], lb = limits[b.id]
            let ea = la?.error != nil, eb = lb?.error != nil
            if ea != eb { return !ea }
            let fa = la?.isFresh == true, fb = lb?.isFresh == true
            if fa != fb { return fa }
            return Self.peakUsage(la) < Self.peakUsage(lb)
        }
    }

    func evaluateOverflow() {
        defer { writeRoutes() }
        for t in Tool.allCases { evaluateOverflow(t) }
    }

    private func evaluateOverflow(_ tool: Tool) {
        func peak(_ l: Limits) -> Double { max(l.fiveHour?.percent ?? 0, l.weekly?.percent ?? 0) }
        let thr = config.overflowThreshold, list = config.accounts(tool)
        let cur = tool == .claude ? active : activeCodex
        guard config.autoOverflow, let cur, let cl = limits[cur.id], peak(cl) >= thr else { return }
        if let t = tool == .claude ? AnchorRuntime.lastMove : CodexRuntime.lastMove, Date().timeIntervalSince(t) < 600 { return }
        let best = list   // candidates: same tool only
            .filter { !$0.pending && $0.id != cur.id }
            .compactMap { a -> (Account, Double, Bool)? in
                guard let l = limits[a.id], l.error == nil, peak(l) < thr else { return nil }
                return (a, peak(l), l.isFresh)
            }
            .min { x, y in x.2 != y.2 ? x.2 : x.1 < y.1 }   // fresh first, then lowest peak
        guard let new = best?.0 else { return }
        let five = (cl.fiveHour?.percent ?? 0) >= (cl.weekly?.percent ?? 0)
        let what = "\(cur.name) hit \(Int(peak(cl)))% of its \(five ? "5h" : "weekly") limit."
        let text = tool == .claude ? "Switched to \(new.name). \(what)" : "Codex switched to \(new.name). \(what)"
        if tool == .claude { AnchorRuntime.lastMove = Date() } else { CodexRuntime.lastMove = Date() }
        config.setDefaultID(new.id, tool)
        save()
        if tool == .claude, lastSession?.accountID == cur.id { overflowSuggestion = new.id }
        banner = text
        if Bundle.main.bundleIdentifier != nil {
            let c = UNMutableNotificationContent()
            c.title = "Anchor"
            c.body = text
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }
}

/// Refresh bookkeeping: one at a time, and the last attempt (not success) drives the auto-refresh throttle.
@MainActor enum LimitsRuntime { static var running = false, again = false; static var lastAttempt: Date? }

/// Codex's own overflow cooldown, beside AnchorRuntime.lastMove (Claude's).
@MainActor enum CodexRuntime {
    static var lastMove: Date?
    static var live: [String: CodexLimitSnapshot] = [:]   // accountID -> last live read
    static var liveAsked: [String: Date] = [:]
}
