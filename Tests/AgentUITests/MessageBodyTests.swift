import AgentCore
import AppKit
import SwiftUI
import XCTest
@testable import AgentUI

final class MessageBodyTests: XCTestCase {
    @MainActor
    func testRichBodyFitsTheTranscriptColumn() throws {
        let sample = """
            ## Before the release

            The **message layout** is finished. Open the [manual](https://example.com), or copy the command below.

            1. Check the state first
            2. Then run the checks

            > The draft stays in this conversation.

            ```swift
            func check() {
                print("ready")
            }
            ```

            | Item | Result |
            |---|---|
            | Build | Finished |
            | Preview | Passed |
            """
        let layout = try XCTUnwrap(MessageLayout.markdown(sample))
        for dark in [false, true] {
            for width: CGFloat in [320, 400] {
                let view = VStack(alignment: .leading, spacing: 14) {
                    Label("Muse", systemImage: "bubble.left.and.text.bubble.right")
                        .font(Style.title)
                    Hairline()
                    MessageBodyView(text: sample, layout: layout)
                }
                .foregroundStyle(Style.ink)
                .padding(16)
                .frame(width: width, alignment: .leading)
                .background(Style.panel)
                .environment(\.colorScheme, dark ? .dark : .light)
                let panel = OffscreenPanel(view, dark: dark)
                XCTAssertEqual(panel.host.fittingSize.width, width, accuracy: 1)
                XCTAssertGreaterThan(panel.host.fittingSize.height, 240)
                if let folder = ProcessInfo.processInfo.environment["YOURTURNBAR_LAYOUT_PREVIEW_DIR"] {
                    let name = "message-\(Int(width))-\(dark ? "dark" : "light").png"
                    let path = URL(fileURLWithPath: folder).appendingPathComponent(name)
                    try XCTUnwrap(panel.png(dark: dark)).write(to: path)
                }
            }
        }
    }

    @MainActor
    private func height<Content: View>(_ view: Content) -> CGFloat { OffscreenPanel(view.frame(width: 340)).host.fittingSize.height }

    /// Every row is as high as its highest cell needs, measured on the same text alone.
    @MainActor
    func testTableRowsHoldAllLines() {
        func cell(_ text: String) -> CGFloat {
            OffscreenPanel(Text(text).font(.callout).lineSpacing(3).fixedSize(horizontal: false, vertical: true).frame(width: 126)).host
                .fittingSize.height + 12
        }
        let long = "Deletes the old folder but keeps the backup copy on the disk",
            longer = long + ", and then it starts the whole build again"
        let rows = [["Clean up", long], [longer, "Keep"], ["Short"]]
        let table = MessageLayout([.table(rows.map { $0.map { [MessageSpan($0)] } }, hasHeader: false)])
        XCTAssertGreaterThan(cell(long), 2 * cell("Keep") - 12)
        XCTAssertEqual(height(MessageBodyView(text: "", layout: table)), cell(long) + cell(longer) + cell("Short"), accuracy: 3)
        // Wider than the panel: it scrolls, and is not higher than its cells.
        let wide = MessageLayout([.table([(0..<6).map { [MessageSpan("A column with words \($0)")] }], hasHeader: true)])
        XCTAssertLessThan(height(MessageBodyView(text: "", layout: wide)), 60)
    }

    @MainActor
    func testLinksShowWhereTheyLead() throws {
        let bank = try XCTUnwrap(URL(string: "https://evil.example/a")), guide = try XCTUnwrap(URL(string: "https://example.com/docs"))
        let spans = [
            MessageSpan("Open "), MessageSpan("bank", bold: true, link: bank), MessageSpan(".example", link: bank), MessageSpan(" or "),
            MessageSpan("guide", link: guide),
        ]
        let shown = MessageBodyView.attributed(spans)
        XCTAssertEqual(String(shown.characters), "Open bank.example (evil.example) or guide")
        XCTAssertEqual(shown.runs.filter { $0.link != nil }.map { String(shown[$0.range].characters) }, ["bank", ".example", "guide"])
        XCTAssertEqual(MessageBodyView.targets(spans), "bank.example: https://evil.example/a\nguide: https://example.com/docs")
        XCTAssertEqual(MessageBodyView.targets([MessageSpan("no link")]), "")
    }
}
