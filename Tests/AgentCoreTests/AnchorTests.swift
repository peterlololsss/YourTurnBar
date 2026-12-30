import XCTest
@testable import AgentCore

/// After a restart Muse shows more old history at the top of its page.
/// A text is given as author and length.
final class AnchorTests: XCTestCase {
    private let oldTrail = """
        a358 u466 a365 a527 u622 a385 a594 u12 a2 u12 a2 u12 a2 u12 a2 u12 a2 u65 a62 u2 a38 u65 a62 u2 a50 u12 a2 u12 a2 \
        u12 a2 a257 a4 a71 a90 u12 a2 u65 a62 u2 a38 u12 a2 u12 a2 u114 a101 u65b u12
        """.split(separator: " ").map(String.init)
    private let newPage = """
        u22 u236 u280 u320 u466 u622 u12 u12 a2 u12 a2 u12 a2 u12 a2 u65 a62 u2 a38 u65 a62 u2 a50 u12 a2 u12 a2 u12 a2 \
        a257 a4 a71 a90 u12 a2 u65 a62 u2 a38 u12 a2 u12 a2 u114 a101 u12
        """.split(separator: " ").map(String.init)

    func testRecordedRestartBringsNothingNew() {
        for length in [oldTrail.count, 39] {
            let trail = Array(oldTrail.suffix(length))
            XCTAssertEqual(TranscriptMerger.merge(trail: trail, visible: newPage, newArrival: false).newIndices, [], "\(length)")
            // One real reply after it is the only news.
            XCTAssertEqual(TranscriptMerger.merge(trail: trail, visible: newPage + ["a7"], newArrival: false).newIndices, [46], "\(length)")
        }
    }

    func testRecordedRestartInTheArchive() {
        let now = Date()
        var archive = AgentArchive()
        archive.merge(MessageWindow(oldTrail.suffix(39).dropLast(2).map(message)), now: now)
        for (index, text) in ["u65b", "u12"].enumerated() {
            let sent = OutgoingMessage(text: text)
            archive.beginSend(sent, now: now.addingTimeInterval(Double(index)))
            archive.finishSend(sent.id, .sent)
        }
        archive.markAllRead()
        let before = archive.items.map(\.text)
        XCTAssertEqual(archive.merge(MessageWindow(newPage.map(message)), now: now.addingTimeInterval(20)), [])
        XCTAssertEqual(archive.items.map(\.text), before)
        XCTAssertEqual(archive.items.filter { !$0.isRead }.count, 0)
    }

    func testLongestMatchWinsOverALaterShortOne() {
        // The new part repeats three old messages that the trail holds further up.
        let trail = ["r1", "r2", "r3", "x", "k1", "k2", "k3", "k4", "k5"]
        XCTAssertEqual(new(trail, ["k1", "k2", "k3", "k4", "k5", "n", "r1", "r2", "r3"]), [5, 6, 7, 8])
        // Only the end of the trail is left at the top of the page.
        XCTAssertEqual(new(trail, ["k4", "k5", "n", "r1", "r2", "r3"]), [2, 3, 4, 5])
        // The run stands in the unknown old part as well.
        XCTAssertEqual(new(["k1", "k2", "k3"], ["o", "k1", "k2", "p", "k1", "k2", "k3", "n"]), [7])
    }

    /// Several messages of ours in a row, sent before anyone looked again: they do not hide what came before them.
    func testOwnMessagesInARowDoNotHideAnUnseenReply() {
        let now = Date()
        var archive = AgentArchive()
        archive.merge(MessageWindow(["a1", "u1"].map(message)), now: now)
        for text in ["u2", "u3", "u4"] {
            let sent = OutgoingMessage(text: text)
            archive.beginSend(sent, now: now)
            archive.finishSend(sent.id, .sent)
        }
        let page = ["a1", "u1", "a2", "u2", "u3", "u4", "a3"]
        XCTAssertEqual(archive.merge(MessageWindow(page.map(message)), now: now).map(\.text), ["a2", "a3"])
        XCTAssertEqual(archive.items.map(\.text), page)
    }

    // MARK: Random conversations

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private struct Score { var looks = 0, wrongLooks = 0, lost = 0, extra = 0, wrongRuns = 0 }

    /// Conversations in which short texts and whole runs return. The page grows at the top or gets shorter
    /// when the vendor restarts, some old messages are missing there, and what was not delivered is gone.
    private func play(runs: Int, repeats: Bool) -> Score {
        var score = Score()
        for run in 0..<runs {
            var random = Random(state: UInt64(run) &* 7919 &+ (repeats ? 1 : 2)), number = 0
            var talk: [String] = []
            func more(_ count: Int) -> [String] {
                var result: [String] = []
                while result.count < count {
                    let kind = Int.random(in: 0..<10, using: &random), all = talk + result
                    if repeats, kind < 2, all.count > 8 {
                        let start = Int.random(in: 0..<(all.count - 6), using: &random)
                        result += all[start..<(start + Int.random(in: 2...6, using: &random))]
                    } else if repeats, kind < 6 {
                        result += [["u12", "a2"], ["u2", "a38"], ["u65", "a62"], ["u12"], ["a2"]].randomElement(using: &random)!
                    } else {
                        number += 1
                        result.append((Bool.random(using: &random) ? "u" : "a") + "n\(number)")
                    }
                }
                return Array(result.prefix(count))
            }
            talk = more(Int.random(in: 30...90, using: &random))
            var start = Int.random(in: 0..<(talk.count - 5), using: &random)
            var hidden: Set<Int> = [], now = Date(timeIntervalSince1970: 1_000_000)
            func page() -> [String] { talk.indices.filter { $0 >= start && !hidden.contains($0) }.suffix(60).map { talk[$0] } }
            var archive = AgentArchive()
            archive.merge(MessageWindow(page().map(message)), now: now)
            var isWrong = false
            for _ in 0..<12 {
                now.addTimeInterval(30)
                let added = more([0, 0, 1, 1, 2, 3, 5].randomElement(using: &random)!)
                let restarts = Int.random(in: 0..<3, using: &random) == 0
                talk += added
                if restarts {
                    let known = max(0, talk.count - added.count - 3), oldStart = start
                    start = Int.random(in: 0...known, using: &random)
                    // The older part is not the same as it was.
                    if start < oldStart {
                        for index in start..<oldStart where Int.random(in: 0..<5, using: &random) == 0 { hidden.insert(index) }
                    }
                }
                let window = MessageWindow(page().map(message), newArrival: !added.isEmpty && !restarts)
                let found = archive.merge(window, now: now).map(\.text)
                score.looks += 1
                guard found != added else { continue }
                isWrong = true
                score.wrongLooks += 1
                var rest = found
                for text in added { if let place = rest.firstIndex(of: text) { rest.remove(at: place) } else { score.lost += 1 } }
                score.extra += rest.count
            }
            if isWrong { score.wrongRuns += 1 }
        }
        return score
    }

    func testRandomRestartsWithoutRepeatedTexts() {
        let score = play(runs: 150, repeats: false)
        print("ANCHOR unique:", score)
        XCTAssertEqual(score.wrongLooks, 0, "\(score)")
    }

    func testRandomRestartsWithRepeatedTextsAndRuns() {
        let score = play(runs: 400, repeats: true)
        print("ANCHOR repeats:", score)
        // Without a signal a repeated end cannot always be told from nothing new.
        XCTAssertLessThan(score.wrongLooks * 100, score.looks, "\(score)")
        XCTAssertLessThan(score.extra * 200, score.looks, "\(score)")
    }

    private func new(_ trail: [String], _ page: [String]) -> [Int] {
        TranscriptMerger.merge(trail: trail, visible: page, newArrival: false).newIndices
    }
    private func message(_ text: String) -> ObservedMessage { ObservedMessage(text: text, author: text.hasPrefix("u") ? .user : .agent) }
}
