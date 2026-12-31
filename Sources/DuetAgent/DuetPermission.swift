import AgentCore
import AXKit
import Foundation

/// Recognizes native permission controls for display. The decision stays in the vendor app.
enum DuetPermission {
    private static let allows: Set<String> = [
        "allow", "allow once", "allow access", "allow this time", "allow for this session", "always allow", "approve",
    ]
    private static let denies: Set<String> = ["deny", "deny with comment", "don't allow", "don’t allow", "decline"]
    private static let reviews: Set<String> = ["review", "review request", "review permissions", "review access"]
    private static let markers = [
        "approval required", "approval request", "permission required", "permission request",
        "tool approval", "requires your approval", "needs your permission", "requests permission",
    ]

    static func isDialog(_ node: AXNode) -> Bool {
        ["AXSheet", "AXDialog"].contains(node.role) || ["AXDialog", "AXApplicationDialog"].contains(node.subrole)
    }

    static func statusCard(_ node: AXNode, actions: [String]) -> ActionCard? {
        guard !node.isBusy, node.children.isEmpty,
            node.role == "AXHeading" || node.role == "AXStaticText" && actions == ["AXPress"],
            DuetWindow.messagePosition(node.label) == nil
        else { return nil }
        let title = node.label.isEmpty ? node.text : node.label
        let words = title.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".…:")))
        guard ["approval required", "permission required"].contains(words.lowercased()) else { return nil }
        return makeCard(body: title)
    }

    static func card(in node: AXNode) -> ActionCard? {
        guard !node.isBusy, isDialog(node) || node.role == "AXGroup" else { return nil }
        let children = node.all
        guard !children.contains(where: { $0.label.hasPrefix("Answer with one click:") }) else { return nil }

        let controls = Set(
            children.filter { $0.role == "AXButton" && $0.isEnabled }.map {
                $0.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            })
        let hasAllow = !controls.isDisjoint(with: allows)
        let hasDeny = !controls.isDisjoint(with: denies)
        let hasReview = !controls.isDisjoint(with: reviews)
        var seen = Set<String>()
        let text = children.filter {
            ["AXHeading", "AXStaticText", "AXLink"].contains($0.role) || $0 == node && isDialog(node)
        }.compactMap { piece -> String? in
            let words = (piece.text.isEmpty ? piece.label : piece.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty, seen.insert(words).inserted else { return nil }
            return words
        }
        let describesPermission = text.contains { line in markers.contains(where: line.lowercased().contains) }
        let showsOneTimeDecision = controls.contains("allow once") && hasDeny
        guard describesPermission && (hasAllow || hasDeny || hasReview) || showsOneTimeDecision else { return nil }
        return makeCard(body: text.joined(separator: "\n\n"))
    }

    private static func makeCard(body: String) -> ActionCard {
        var card = ActionCard(
            id: "", kind: .approval, title: "Duet requests permission", body: body,
            options: [], staysAfterAnswer: false, hasStableIdentity: true)
        card.id = "duet-permission." + card.fingerprint
        return card
    }
}
