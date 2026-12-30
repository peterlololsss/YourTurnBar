import AgentCore
import Foundation
import XCTest

final class MessageLayoutTests: XCTestCase {
    func testMarkdownKeepsBlockAndInlineStructure() throws {
        let layout = try XCTUnwrap(
            MessageLayout.markdown(
                """
                ## Release

                Use **one** [link](https://example.com) and `flag`.

                3. First step
                   - Nested step

                > Review the result.

                | Name | State |
                |---|---|
                | Build | Ready |

                ```swift
                if ready {
                    print("ok")
                }
                ```
                """))
        XCTAssertEqual(layout.blocks.count, 7)
        guard case .heading(let heading, level: 2) = layout.blocks[0],
            case .paragraph(let paragraph) = layout.blocks[1],
            case .listItem(_, ordinal: 3, depth: 0) = layout.blocks[2],
            case .listItem(_, ordinal: nil, depth: 1) = layout.blocks[3],
            case .quote = layout.blocks[4],
            case .table(let rows, hasHeader: true) = layout.blocks[5],
            case .code(let code, language: "swift") = layout.blocks[6]
        else {
            return XCTFail("Message lost its structure")
        }
        XCTAssertEqual(heading.map(\.text).joined(), "Release")
        XCTAssertTrue(paragraph.contains { $0.text == "one" && $0.bold })
        XCTAssertEqual(paragraph.first(where: { $0.text == "link" })?.safeLink?.host, "example.com")
        XCTAssertTrue(paragraph.contains { $0.text == "flag" && $0.code })
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(code.contains("\n    print"))
        XCTAssertTrue(layout.copyText.contains("\n    print"))
        XCTAssertNil(MessageSpan("file", link: URL(string: "file:///tmp/example")).safeLink)
    }

    func testFormattingUpdatesTheExistingArchiveItemWithoutChangingItsReadState() throws {
        let native = MessageLayout([.code("let x = 1", language: nil)])
        let markdown = try XCTUnwrap(MessageLayout.markdown("```swift\nlet x = 1\n```"))
        var archive = AgentArchive()
        archive.merge(MessageWindow([ObservedMessage(text: "let x = 1", author: .agent)]), now: Date())
        let original = try XCTUnwrap(archive.items.first)
        let legacy = try JSONDecoder().decode(AgentArchive.self, from: JSONEncoder().encode(archive))
        XCTAssertNil(legacy.items.first?.layout)
        archive.merge(MessageWindow([ObservedMessage(text: original.text, author: .agent, layout: native)]), now: Date())
        XCTAssertEqual(archive.items.first?.layout, native)
        archive.merge(MessageWindow([ObservedMessage(text: original.text, author: .agent, layout: markdown)]), now: Date())
        archive.merge(MessageWindow([ObservedMessage(text: original.text, author: .agent, layout: native)]), now: Date())
        XCTAssertEqual(archive.items.count, 1)
        XCTAssertEqual(archive.items.first?.layout, markdown)
        XCTAssertEqual(archive.items.first?.id, original.id)
        XCTAssertEqual(archive.items.first?.isRead, original.isRead)
    }

    func testSingleLineBreaksStay() throws {
        let layout = try XCTUnwrap(MessageLayout.markdown("Address:\n1 Main St\n**City**\n\n> one\n> *two*\n\n- three\n  four"))
        XCTAssertEqual(layout.copyText, "Address:\n1 Main St\nCity\n\n> one\n> two\n\n• three\n  four")
    }

    func testSecondParagraphOfAnItemHasNoMarker() throws {
        let layout = try XCTUnwrap(MessageLayout.markdown("1. First\n\n   More text\n   - Inside\n\n   Last\n2. Second"))
        XCTAssertEqual(
            layout.blocks,
            [
                .listItem([MessageSpan("First")], ordinal: 1, depth: 0), .listText([MessageSpan("More text")], ordinal: 1, depth: 0),
                .listItem([MessageSpan("Inside")], ordinal: nil, depth: 1), .listText([MessageSpan("Last")], ordinal: 1, depth: 0),
                .listItem([MessageSpan("Second")], ordinal: 2, depth: 0),
            ])
        XCTAssertEqual(layout.copyText, "1. First\n\n   More text\n\n  • Inside\n\n   Last\n\n2. Second")
        XCTAssertEqual(try JSONDecoder().decode(MessageLayout.self, from: JSONEncoder().encode(layout)), layout)
    }

    func testCopyNamesTheTargetOfALink() throws {
        let layout = try XCTUnwrap(
            MessageLayout.markdown(
                "[**the** guide](https://example.com/docs), https://example.com/a and [me@example.com](mailto:me@example.com)"))
        XCTAssertEqual(layout.copyText, "the guide (https://example.com/docs), https://example.com/a and me@example.com")
    }

    func testAddressThatLeadsElsewhereIsNoticed() throws {
        func host(_ words: String, _ link: String) throws -> String? {
            MessageSpan.pieces([MessageSpan(words, link: try XCTUnwrap(URL(string: link)))])[0].otherHost
        }
        for words in [
            "https://bank.example", "bank.example", "www.bank.example/login", "Go to bank.example.", "http://bank.example:80/a?b",
            "192.168.0.1",
            "https://evil.example@bank.example", "bаnk.example", "help@bank.example",
        ] {
            XCTAssertEqual(try host(words, "https://evil.example/bank.example"), "evil.example", words)
        }
        XCTAssertEqual(try host("help@bank.example", "mailto:help@evil.example?subject=a"), "help@evil.example")
        for words in ["install guide", "evil.example", "https://www.evil.example/other", "version 1.2.3", "e.g. this", "10:30"] {
            XCTAssertNil(try host(words, "https://evil.example/a"), words)
        }
    }

    /// The words of a stored message change on the first look after an update. The old layout says the old words.
    func testStoredLayoutGoesWithItsText() throws {
        let markdown = try XCTUnwrap(MessageLayout.markdown("**old** words")),
            native = MessageLayout([.paragraph([MessageSpan("new", bold: true)])])
        let before = [ObservedMessage(text: "u1", author: .user), ObservedMessage(text: "a1", author: .agent)]
        func archive(_ layout: MessageLayout) -> AgentArchive {
            var archive = AgentArchive()
            archive.merge(MessageWindow(before + [ObservedMessage(text: "old words", author: .agent, layout: layout)]), now: Date())
            return archive
        }
        var changed = archive(markdown)
        changed.merge(
            MessageWindow(before + [ObservedMessage(text: "new", author: .agent, formerly: ["old words"], layout: native)]), now: Date(),
            isTimeKnown: false)
        XCTAssertEqual(changed.items.map(\.text), ["u1", "a1", "new"])
        XCTAssertEqual(changed.items.last?.layout, native)

        func again(_ stored: MessageLayout, _ layout: MessageLayout?, isPlain: Bool = false) -> MessageLayout? {
            var archive = archive(stored)
            archive.merge(
                MessageWindow(before + [ObservedMessage(text: "old words", author: .agent, layout: layout, isPlain: isPlain)]), now: Date())
            XCTAssertEqual(archive.items.count, 3)
            return archive.items.last?.layout
        }
        XCTAssertEqual(again(markdown, nil), markdown)
        XCTAssertEqual(again(markdown, native), markdown)
        XCTAssertNil(again(native, nil))
        XCTAssertNil(again(markdown, nil, isPlain: true))
    }

    func testFileNameIsNoAddress() throws {
        func host(_ words: String, _ link: String = "https://github.com/a/b") throws -> String? {
            MessageSpan.pieces([MessageSpan(words, link: try XCTUnwrap(URL(string: link)))])[0].otherHost
        }
        for words in ["README.md", "main.swift", "Node.js", "Open README.md.", "“app.config.ts”"] { XCTAssertNil(try host(words), words) }
        for words in [
            "https://readme.md", "www.readme.md", "me@readme.md", "10.0.0.1", "readme.md:443", "readme.md/start", "bank.example",
            "photos.zip", "shop.com.py",
        ] {
            XCTAssertEqual(try host(words), "github.com", words)
        }
        XCTAssertNil(try host("https://readme.md", "https://readme.md/start"))
    }
}
