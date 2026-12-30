import AgentCore
import AgentMenus
import CryptoKit
import Foundation

/// Pure translation of the mirrored menu into what the panel shows. No window, no process, no Accessibility.
enum DuetMenu {
    /// Duet shows its menu in the system's language. These are its own labels in English, Simplified and Traditional
    /// Chinese, from its Localizable.loctable. Only the English menu was tried. Rows in other languages count as unknown.
    private enum Words {
        static let needsYou: Set = ["Needs you", "需要您处理", "待您處理"]
        static let newReplies = #"^[0-9]+ (new repl(y|ies)|条新回复|則新回覆)$"#
        /// Rows that change a setting only.
        static let settings: Set = [
            "Stop Sharing", "停止共享", "停止分享", "Pause Sharing", "暂停共享", "暫停分享",
            "Turn Off Always Allow", "关闭“始终允许”", "關閉「一律允許」", "Ask Each Time", "每次询问", "每次詢問",
        ]
        /// Raises the protection.
        static let alwaysAllowOff = ["turn off always allow", "关闭“始终允许”", "關閉「一律允許」"]
        /// Parts of rows. Those for "without asking", signing out and quitting are not in that file, so common words are taken.
        static let risky = [
            "stop sharing", "resume sharing", "always allow", "allow always", "without asking", "don't ask", "don’t ask",
            "sign out", "log out", "quit",
            "停止共享", "恢复共享", "继续共享", "始终允许", "总是允许", "一律允许", "不再询问", "不询问", "无需询问", "不要询问",
            "退出", "登出", "注销",
            "停止分享", "繼續分享", "恢復分享", "始終允許", "總是允許", "一律允許", "不再詢問", "不詢問", "無需詢問", "不要詢問",
            "結束", "離開",
        ]
    }

    /// Digest of everything the user could have seen, so a changed menu is noticed before the press.
    static func token(_ snapshot: MenuSnapshot) -> String {
        var hash = SHA256()
        func add(_ text: String) { hash.update(data: Data("\(text.utf8.count):\(text)".utf8)) }
        func add(_ rows: [MenuRow]) {
            add("\(rows.count)")
            for row in rows {
                add(row.title)
                add(row.enabled ? "1" : "0")
                add(row.mark.map { "m" + $0 } ?? "-")
                add(row.children)
            }
        }
        add("\(snapshot.pid)")
        add(snapshot.title)
        add(snapshot.status.map { "s" + $0 } ?? "-")
        add(snapshot.rows)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Rows in the order of the menu, submenus directly after their parent. All in one group, because
    /// a line such as "… without asking" explains the command below it.
    static func functions(_ snapshot: MenuSnapshot) -> [VendorFunction] {
        let token = token(snapshot)
        var result: [VendorFunction] = []
        if let status = snapshot.status, !snapshot.rows.contains(where: { $0.title == status || $0.title.hasPrefix(status + ", ") }) {
            result.append(
                VendorFunction(
                    id: VendorFunctionID(rawValue: "menu.status"), title: status, group: .app,
                    control: .label, isVerified: true, token: token))
        }
        func add(_ rows: [MenuRow], _ parent: [Int]) {
            for (index, row) in rows.enumerated() where !row.isSeparator {
                let path = parent + [index]
                let isNamed = !row.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let canPress = snapshot.actionableRow(at: path) != nil
                let control: FunctionControl
                if !canPress {
                    control = .label
                } else if let mark = row.mark, !mark.isEmpty {
                    control = .toggle(isOn: mark == "–" ? nil : true)
                } else {
                    control = .button
                }
                result.append(
                    VendorFunction(
                        id: .menuRow(path), title: isNamed ? row.title : "Untitled menu item", group: .app, control: control,
                        sideEffect: canPress ? sideEffect(row.title) : .none,
                        needsSecondClick: canPress && needsSecondClick(row.title),
                        isVerified: !canPress || pressedLive.contains(row.title), token: token))
                add(row.children, path)
            }
        }
        add(snapshot.rows, [])
        return result
    }

    static func path(of id: VendorFunctionID) -> [Int]? {
        let parts = id.rawValue.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count > 1, parts[0] == "menu" else { return nil }
        let path = parts.dropFirst().compactMap { Int($0) }
        return path.count == parts.count - 1 ? path : nil
    }

    /// What DuetAdapter reports as status, or a row, because it looks for the English rows only. No status is not proof that nobody waits, because the
    /// closed menu was seen without these rows while a question was open. So never `.none`.
    static func unread(_ snapshot: MenuSnapshot) -> VendorUnread {
        func isNews(_ text: String) -> Bool {
            Words.needsYou.contains(text) || text.range(of: Words.newReplies, options: .regularExpression) != nil
        }
        let isAnyNews = snapshot.status.map(isNews) ?? snapshot.rows.contains { isNews($0.title) }
        return isAnyNews ? .some : .unknown
    }

    /// Measured: while a task waits, the icon's title is "Needs you", and about a second later
    /// there is a row with these words that opens the task. Both went about a second after the answer. A
    /// question in a chat gave no sign at all, so an empty result never means that nobody waits.
    static func waiting(_ snapshot: MenuSnapshot) -> [ActionCard] {
        let row = snapshot.rows.firstIndex { Words.needsYou.contains($0.title) }
        guard row != nil || snapshot.status.map(Words.needsYou.contains) == true else { return [] }
        // The title comes without a row at first, and a row that cannot be pressed has no function.
        let path = row.map { [$0] }.flatMap { snapshot.actionableRow(at: $0) == nil ? nil : $0 }
        // Always the English title: the panel recognizes the card by it.
        return [
            ActionCard(
                id: "needs-you.\(snapshot.pid)", kind: .handOff, title: "Needs you", options: [],
                handOffFunction: path.map(VendorFunctionID.menuRow), staysAfterAnswer: false)
        ]
    }

    static func reason(_ failure: MenuFailure) -> UnreadableReason {
        switch failure {
        case .notRunning: return .notRunning
        case .needsPermission: return .noPermission
        case .unavailable, .changed, .nativeMenuOpen, .uncertain: return .menuUnavailable
        }
    }

    static func outcome(_ failure: MenuFailure?) -> ActionOutcome {
        switch failure {
        case nil: return .done
        case .notRunning: return .notDone(AgentFailure(.notRunning))
        case .needsPermission: return .notDone(AgentFailure(.noPermission))
        case .unavailable: return .notDone(AgentFailure(.cannotRead))
        case .changed: return .notDone(AgentFailure(.cardChanged))
        case .nativeMenuOpen: return .notDone(AgentFailure(.vendorWindowOnScreen))
        case .uncertain: return .uncertain(AgentFailure(.timedOut))
        }
    }

    /// Rows that were pressed in the real app. The effect of every other row is only known from its words.
    private static let pressedLive: Set<String> = ["Open Claude Duet", "Settings…", "Needs you"]

    /// Rows that stop or lower a protection, sign out or quit. Matches too much rather than too little.
    static func needsSecondClick(_ title: String) -> Bool {
        let title = title.lowercased()
        if Words.alwaysAllowOff.contains(where: title.hasPrefix) { return false }
        return Words.risky.contains { title.contains($0) }
    }

    /// Rows known to change a setting only. Of any other row we do not know that it opens nothing.
    private static func sideEffect(_ title: String) -> SideEffect {
        Words.settings.contains(title) ? .none : .opensWindow
    }
}
