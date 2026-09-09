import XCTest
@testable import otis

// MARK: - Verbatim mode

final class TextProcessorVerbatimTests: XCTestCase {
    private func process(
        _ text: String
    ) -> TextProcessor.Outcome {
        TextProcessor.process(text, mode: .verbatim)
    }

    func testPlainText() {
        XCTAssertEqual(
            process("hello world"),
            .inject(body: "hello world", send: false)
        )
    }

    func testTrimsWhitespace() {
        XCTAssertEqual(
            process("  hello  "),
            .inject(body: "hello", send: false)
        )
    }

    func testTrimsNewlines() {
        XCTAssertEqual(
            process("\nhello\n"),
            .inject(body: "hello", send: false)
        )
    }

    func testWhitespaceOnlyDrops() {
        XCTAssertEqual(process("   "), .drop)
    }

    func testEmptyStringDrops() {
        XCTAssertEqual(process(""), .drop)
    }

    func testStopWordInjectedAsText() {
        XCTAssertEqual(
            process("stop"),
            .inject(body: "stop", send: false)
        )
    }

    func testEscapeWordInjectedAsText() {
        XCTAssertEqual(
            process("escape"),
            .inject(body: "escape", send: false)
        )
    }

    func testTerminatorNotStripped() {
        XCTAssertEqual(
            process("hello send"),
            .inject(body: "hello send", send: false)
        )
    }

    func testSymbolsNotReplaced() {
        XCTAssertEqual(
            process("question mark"),
            .inject(
                body: "question mark",
                send: false
            )
        )
    }

    func testSendNeverTrue() {
        XCTAssertEqual(
            process("send"),
            .inject(body: "send", send: false)
        )
    }
}

// MARK: - Dictation mode

final class TextProcessorDictationTests: XCTestCase {
    private func process(
        _ text: String
    ) -> TextProcessor.Outcome {
        TextProcessor.process(text, mode: .dictation)
    }

    func testPlainTextNoTerminator() {
        XCTAssertEqual(
            process("hello world"),
            .inject(body: "hello world", send: false)
        )
    }

    func testTrailingSendStripped() {
        XCTAssertEqual(
            process("hello world send"),
            .inject(body: "hello world", send: true)
        )
    }

    func testTrailingOverNotStripped() {
        XCTAssertEqual(
            process("hello world over"),
            .inject(
                body: "hello world over",
                send: false
            )
        )
    }

    func testTrailingEnterStripped() {
        XCTAssertEqual(
            process("hello world enter"),
            .inject(body: "hello world", send: true)
        )
    }

    func testTrailingSentStripped() {
        XCTAssertEqual(
            process("hello world sent"),
            .inject(body: "hello world", send: true)
        )
    }

    func testTrailingSandStripped() {
        XCTAssertEqual(
            process("hello world sand"),
            .inject(body: "hello world", send: true)
        )
    }

    func testTrailingSubmitStripped() {
        XCTAssertEqual(
            process("hello world submit"),
            .inject(body: "hello world", send: true)
        )
    }

    func testSendAloneInjectsEmptyWithSend() {
        XCTAssertEqual(
            process("send"),
            .inject(body: "", send: true)
        )
    }

    func testStopCommandEscapes() {
        XCTAssertEqual(process("stop"), .escape)
    }

    func testEscapeCommandEscapes() {
        XCTAssertEqual(process("escape"), .escape)
    }

    func testStopCaseInsensitive() {
        XCTAssertEqual(process("Stop"), .escape)
        XCTAssertEqual(process("STOP"), .escape)
    }

    func testStopWithPunctuation() {
        XCTAssertEqual(process("stop."), .escape)
        XCTAssertEqual(process("Stop!"), .escape)
    }

    func testStopWithWhitespace() {
        XCTAssertEqual(process(" stop "), .escape)
    }

    func testEmptyStringDrops() {
        XCTAssertEqual(process(""), .drop)
    }

    func testWhitespaceOnlyDrops() {
        XCTAssertEqual(process("   "), .drop)
    }

    func testTerminatorCaseInsensitive() {
        XCTAssertEqual(
            process("hello Send"),
            .inject(body: "hello", send: true)
        )
    }

    func testTerminatorWithTrailingPunctuation() {
        XCTAssertEqual(
            process("hello send."),
            .inject(body: "hello", send: true)
        )
    }

    func testTerminatorWithExclamation() {
        XCTAssertEqual(
            process("hello Send!"),
            .inject(body: "hello", send: true)
        )
    }

    func testUnicodePunctuationAfterTerminator() {
        XCTAssertEqual(
            process("hello send…"),
            .inject(body: "hello", send: true)
        )
    }

    func testSymbolsNotReplaced() {
        XCTAssertEqual(
            process("question mark"),
            .inject(
                body: "question mark",
                send: false
            )
        )
    }

    func testMidSentenceTerminatorIgnored() {
        XCTAssertEqual(
            process("send me the file"),
            .inject(
                body: "send me the file",
                send: false
            )
        )
    }

    func testStopInSentenceIsInjectedExactly() {
        XCTAssertEqual(
            process("stop the server"),
            .inject(body: "stop the server", send: false)
        )
    }
}

// MARK: - Command mode

final class TextProcessorCommandTests: XCTestCase {
    private func process(
        _ text: String
    ) -> TextProcessor.Outcome {
        TextProcessor.process(text, mode: .command)
    }

    func testPlainTextPassthrough() {
        XCTAssertEqual(
            process("hello world"),
            .inject(body: "hello world", send: false)
        )
    }

    func testTerminatorStripped() {
        XCTAssertEqual(
            process("hello world send"),
            .inject(body: "hello world", send: true)
        )
    }

    func testSendAloneInjectsEmptyWithSend() {
        XCTAssertEqual(
            process("send"),
            .inject(body: "", send: true)
        )
    }

    func testStopCommandEscapes() {
        XCTAssertEqual(process("stop"), .escape)
    }

    func testEscapeCommandEscapes() {
        XCTAssertEqual(process("escape"), .escape)
    }

    func testStopCaseInsensitive() {
        XCTAssertEqual(process("ESCAPE"), .escape)
    }

    func testStopWithPunctuation() {
        XCTAssertEqual(process("escape!"), .escape)
    }

    func testUnicodePunctuationAfterStopCommand() {
        XCTAssertEqual(process("escape…"), .escape)
    }

    func testEmptyStringDrops() {
        XCTAssertEqual(process(""), .drop)
    }

    func testWhitespaceOnlyDrops() {
        XCTAssertEqual(process("   "), .drop)
    }

    // Symbol replacements

    func testQuestionMarkReplaced() {
        XCTAssertEqual(
            process("what is this question mark"),
            .inject(
                body: "what is this?",
                send: false
            )
        )
    }

    func testSlashReplaced() {
        XCTAssertEqual(
            process("src slash main"),
            .inject(body: "src/main", send: false)
        )
    }

    func testUnderscoreReplaced() {
        XCTAssertEqual(
            process("fish underscore add"),
            .inject(
                body: "fish_add",
                send: false
            )
        )
    }

    func testPipeReplaced() {
        XCTAssertEqual(
            process("grep pipe sort"),
            .inject(
                body: "grep | sort",
                send: false
            )
        )
    }

    func testDashDashReplaced() {
        XCTAssertEqual(
            process("git log dash dash oneline"),
            .inject(
                body: "git log --oneline",
                send: false
            )
        )
    }

    func testAtSymbolEmailForm() {
        XCTAssertEqual(
            process("che at symbol gmail.com"),
            .inject(
                body: "che@gmail.com",
                send: false
            )
        )
    }

    func testSymbolsWithTerminator() {
        XCTAssertEqual(
            process(
                "grep slash review send"
            ),
            .inject(
                body: "grep/review",
                send: true
            )
        )
    }

    func testMultipleSymbols() {
        XCTAssertEqual(
            process("a pipe b pipe c"),
            .inject(
                body: "a | b | c",
                send: false
            )
        )
    }

    func testPbpasteNormalized() {
        XCTAssertEqual(
            process("PB paste"),
            .inject(body: "pbpaste", send: false)
        )
    }

    func testLeadingSlash() {
        XCTAssertEqual(
            process("slash review"),
            .inject(body: "/review", send: false)
        )
    }

    func testSpelledLettersJoined() {
        XCTAssertEqual(
            process("L. S. Space dash L. A."),
            .inject(body: "ls -la", send: false)
        )
        XCTAssertEqual(
            process("C. D. tilde"),
            .inject(body: "cd~", send: false)
        )
        // a lone spelled letter is prose
        XCTAssertEqual(
            process("plan A. then B"),
            .inject(body: "plan A. then B", send: false)
        )
    }

    func testLiteralHyphenStaysTight() {
        XCTAssertEqual(
            process("Ls-La."),
            .inject(body: "ls-La", send: false)
        )
        XCTAssertEqual(
            process("git log space - n five"),
            .inject(body: "git log -n 5", send: false)
        )
    }

    func testLeadingCapitalLowercased() {
        XCTAssertEqual(
            process("Git status"),
            .inject(body: "git status", send: false)
        )
    }

    func testTrailingPeriodStripped() {
        XCTAssertEqual(
            process("Slash review."),
            .inject(body: "/review", send: false)
        )
    }

    func testStandaloneDotPreserved() {
        XCTAssertEqual(
            process("dot"),
            .inject(body: ".", send: false)
        )
    }

    func testStandaloneDotWithTerminator() {
        XCTAssertEqual(
            process("dot send"),
            .inject(body: ".", send: true)
        )
    }

    func testMultiPunctuationTerminator() {
        XCTAssertEqual(
            process("hello send..."),
            .inject(body: "hello", send: true)
        )
    }

    func testCancelEscapes() {
        XCTAssertEqual(process("cancel"), .escape)
        XCTAssertEqual(
            process("Cancel."),
            .escape
        )
    }

    func testSingleDash() {
        XCTAssertEqual(
            process("git checkout dash"),
            .inject(
                body: "git checkout-",
                send: false
            )
        )
        XCTAssertEqual(
            process("git checkout -"),
            .inject(body: "git checkout-", send: false)
        )
        XCTAssertEqual(
            process("git checkout space -"),
            .inject(body: "git checkout -", send: false)
        )
    }

    func testSpokenDashChain() {
        XCTAssertEqual(
            process("one dash two dash three"),
            .inject(body: "1-2-3", send: false)
        )
    }

    func testHyphenatedFilename() {
        XCTAssertEqual(
            process("apple dash program dash a dot md"),
            .inject(body: "apple-program-a.md", send: false)
        )
        XCTAssertEqual(
            process("apple-program-a.md"),
            .inject(body: "apple-program-a.md", send: false)
        )
    }

    func testExplicitSpaceBeforeFlag() {
        XCTAssertEqual(
            process("ls space dash la"),
            .inject(body: "ls -la", send: false)
        )
    }

    func testAddSymbolPassthrough() {
        XCTAssertEqual(
            process("add symbol support"),
            .inject(
                body: "add symbol support",
                send: false
            )
        )
    }
}
