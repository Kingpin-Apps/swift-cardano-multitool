import Foundation
import SwiftCardanoCore
import Testing

@testable import SwiftCardanoMultitool

@Suite("displaySafe")
struct DisplaySafeTests {

    @Test("control, invisible and direction characters are shown as escapes", arguments: [
        ("a\u{1b}[2Kb", "a\\u{1b}[2Kb"),
        ("a\r\nb", "a\\u{d}\\u{a}b"),
        ("\u{7}\u{7f}\u{9b}31m", "\\u{7}\\u{7f}\\u{9b}31m"),
        ("abc\u{202e}cba", "abc\\u{202e}cba"),
        ("a\u{2028}b", "a\\u{2028}b"),
    ])
    func escapes(_ text: String, expected: String) {
        #expect(text.displaySafe() == expected)
    }

    @Test("ordinary text stays as it is", arguments: ["Café ₳ 日本語", "emoji 👩‍👩‍👧 flag", "https://example.com/a?b=c#d"])
    func keepsText(_ text: String) {
        #expect(text.displaySafe() == text)
    }

    @Test("line breaks stay only when asked for")
    func newlines() {
        #expect("a\nb\u{1b}".displaySafe(keepingNewlines: true) == "a\nb\\u{1b}")
    }

    @Test("a decoded file cannot move the cursor, as text or as JSON")
    func textView() throws {
        let url = "https://x/a\u{1b}7\u{1b}[2A\r\u{1b}[2KDeposit Return Address: other\u{1b}8"
        let proposal = try ProposalProcedure(
            deposit: 1,
            rewardAccount: Data([0xE0]) + Data(repeating: 1, count: 28),
            govAction: .infoAction(InfoAction()),
            anchor: Anchor(anchorUrl: try Url(url), anchorDataHash: AnchorDataHash(payload: Data(repeating: 1, count: 32)))
        )
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scm-tests-\(UUID().uuidString).action")
        defer { try? FileManager.default.removeItem(at: folder) }
        try proposal.save(to: folder.path, overwrite: true)

        let view = try TextViewDecoder().view(fileData: try Data(contentsOf: folder), source: "a\u{1b}b")
        for output in [view.text(colored: false), view.json()] {
            #expect(!output.unicodeScalars.contains { $0.value < 0x20 && $0 != "\n" })
            #expect(output.contains("Deposit Return Address"))
        }
        let object = try JSONSerialization.jsonObject(with: Data(view.json().utf8))
        #expect("\(object)".contains("other"), "the JSON is still valid")
    }
}
