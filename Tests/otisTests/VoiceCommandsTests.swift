import Foundation
import Carbon.HIToolbox
import XCTest
@testable import otis

final class VoiceCommandsTests: XCTestCase {
    func testTrailingSendStripped() {
        let r = VoiceCommands.stripTerminator("hello world send")
        XCTAssertEqual(r.text, "hello world")
        XCTAssertTrue(r.terminated)
    }

    func testTrailingEnterWithPunctuation() {
        let r = VoiceCommands.stripTerminator("Hello world, enter.")
        XCTAssertEqual(r.text, "Hello world,")
        XCTAssertTrue(r.terminated)
    }

    func testCaseInsensitive() {
        let r = VoiceCommands.stripTerminator("do the thing Send!")
        XCTAssertEqual(r.text, "do the thing")
        XCTAssertTrue(r.terminated)
    }

    func testAllTriggerWords() {
        for word in [
            "send", "sent", "sand",
            "submit", "enter", "Sand.",
        ] {
            let r = VoiceCommands.stripTerminator(
                "do the thing \(word)"
            )
            XCTAssertEqual(
                r.text,
                "do the thing",
                "word: \(word)"
            )
            XCTAssertTrue(
                r.terminated,
                "word: \(word)"
            )
        }
    }

    func testOverNotStrippedAnymore() {
        let r = VoiceCommands.stripTerminator(
            "game over"
        )
        XCTAssertEqual(r.text, "game over")
        XCTAssertFalse(r.terminated)
    }

    func testMultiPunctuationTerminator() {
        let r = VoiceCommands.stripTerminator(
            "hello send..."
        )
        XCTAssertEqual(r.text, "hello")
        XCTAssertTrue(r.terminated)
    }

    func testFullWidthCommaTerminator() {
        let result = VoiceCommands.stripTerminator("hello send，")
        XCTAssertEqual(result.text, "hello")
        XCTAssertTrue(result.terminated)
    }

    func testStopWordsAlone() {
        for word in [
            "stop", "escape", "cancel",
            "Stop.", "Escape!", "Cancel.",
            " stop ", "STOP", "CANCEL",
        ] {
            XCTAssertTrue(
                VoiceCommands.isStopCommand(word),
                "word: \(word)"
            )
        }
    }

    func testCancelStopWord() {
        XCTAssertTrue(
            VoiceCommands.isStopCommand("cancel")
        )
        XCTAssertTrue(
            VoiceCommands.isStopCommand("Cancel.")
        )
        XCTAssertTrue(
            VoiceCommands.isStopCommand("CANCEL!")
        )
    }

    func testMultiPunctuationStop() {
        XCTAssertTrue(
            VoiceCommands.isStopCommand("stop...")
        )
        XCTAssertTrue(
            VoiceCommands.isStopCommand("stop?!")
        )
        XCTAssertTrue(
            VoiceCommands.isStopCommand("escape!!")
        )
    }

    func testFullWidthCommaStop() {
        XCTAssertTrue(VoiceCommands.isStopCommand("stop，"))
    }

    func testStopWithinSentenceIgnored() {
        for phrase in [
            "stop the server",
            "please stop",
            "escape hatch",
            "the escape key",
            "stopping",
            "cancel the meeting",
        ] {
            XCTAssertFalse(
                VoiceCommands.isStopCommand(phrase),
                "phrase: \(phrase)"
            )
        }
    }

    func testSendMidSentenceIgnored() {
        let r = VoiceCommands.stripTerminator("send me the file tomorrow")
        XCTAssertEqual(r.text, "send me the file tomorrow")
        XCTAssertFalse(r.terminated)
    }

    func testEnterMidSentenceIgnored() {
        let r = VoiceCommands.stripTerminator("enter the building quickly")
        XCTAssertEqual(r.text, "enter the building quickly")
        XCTAssertFalse(r.terminated)
    }

    func testWordSuffixNotMatched() {
        let r = VoiceCommands.stripTerminator("that was a godsend")
        XCTAssertEqual(r.text, "that was a godsend")
        XCTAssertFalse(r.terminated)
    }

    func testSendAloneJustPressesReturn() {
        let r = VoiceCommands.stripTerminator("send")
        XCTAssertEqual(r.text, "")
        XCTAssertTrue(r.terminated)
    }

    func testEmptyInput() {
        let r = VoiceCommands.stripTerminator("  ")
        XCTAssertEqual(r.text, "")
        XCTAssertFalse(r.terminated)
    }
}

final class SymbolTests: XCTestCase {
    func testAtSymbolInEmail() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("che at symbol gmail.com"),
            "che@gmail.com"
        )
    }

    func testDot() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "gmail dot com"
            ),
            "gmail.com"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "file dot txt"
            ),
            "file.txt"
        )
    }

    func testDotPluralNotMatched() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "connect the dots"
            ),
            "connect the dots"
        )
    }

    func testDotThenAtSymbolEmail() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "che at symbol gmail dot com"
            ),
            "che@gmail.com"
        )
    }

    func testAtSignVariant() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("che at sign proton.me"),
            "che@proton.me"
        )
    }

    func testStandaloneWithWhisperPeriod() {
        XCTAssertEqual(VoiceCommands.replaceSymbols("At symbol."), "@")
    }

    func testWhisperCommasAroundPhraseEaten() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("D, at symbol, gmail.com"),
            "D@gmail.com"
        )
    }

    func testAliasPrefix() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "At symbol, computer do the thing"
            ),
            "@ computer do the thing"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("at symbol computer run it"),
            "@ computer run it"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("That symbol computer run it"),
            "@ computer run it"
        )
    }

    func testMidCommandAliasKeepsSpaces() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "pbpaste | at symbol this is the result"
            ),
            "pbpaste | @ this is the result"
        )
    }

    func testPbpaste() {
        let variants = [
            "pbpaste",
            "PB paste",
            "P.B. paste",
            "P. B. Paste",
            "PB, paste",
        ]
        for variant in variants {
            XCTAssertEqual(
                VoiceCommands.replaceSymbols(variant),
                "pbpaste"
            )
        }
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "pbpaste pipe at symbol fix this"
            ),
            "pbpaste | @ fix this"
        )
    }

    func testOrdinaryPasteIsNotPbpaste() {
        let phrases = [
            "paste",
            "paste it into the doc",
            "PBP",
            "P.B. patient",
            "PB patient",
        ]
        for phrase in phrases {
            XCTAssertEqual(
                VoiceCommands.replaceSymbols(phrase),
                phrase
            )
        }
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "paste pipe grep foo"
            ),
            "paste | grep foo"
        )
    }

    func testSlash() {
        XCTAssertEqual(VoiceCommands.replaceSymbols("slash review"), "/review")
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("Slash, review."),
            "/review."
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("src slash main slash app"),
            "src/main/app"
        )
    }

    func testForwardSlash() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "forward slash review"
            ),
            "/review"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "src forward slash main"
            ),
            "src/main"
        )
    }

    func testBackslash() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "C backslash Users"
            ),
            #"C\Users"#
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "C back slash Users"
            ),
            #"C\Users"#
        )
    }

    func testSpace() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "dash space dash"
            ),
            "- -"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "dash dash space dash v"
            ),
            "-- -v"
        )
    }

    func testQuestionMark() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "is this right question mark"
            ),
            "is this right?"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "Is this right, question mark."
            ),
            "Is this right?"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "does it work question mark I hope so"
            ),
            "does it work? I hope so"
        )
    }

    func testUnderscore() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "Fish underscore, add underscore path."
            ),
            "Fish_add_path."
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("my underscore var"),
            "my_var"
        )
    }

    func testDashDash() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "otis install dash dash setup"
            ),
            "otis install --setup"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("otis install - - setup"),
            "otis install --setup"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("run dash, dash, force now"),
            "run --force now"
        )
    }

    func testSingleDash() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "git checkout dash"
            ),
            "git checkout-"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("dash f"),
            "-f"
        )
    }

    func testDashDashStillWorks() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "dash dash setup"
            ),
            "--setup"
        )
    }

    func testAddSymbolPassthrough() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "add symbol support"
            ),
            "add symbol support"
        )
    }

    func testPipe() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "pbpaste pipe at symbol summarize this"
            ),
            "pbpaste | @ summarize this"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("ls pipe grep foo"),
            "ls | grep foo"
        )
    }

    func testPluralNotMatched() {
        // "at" still becomes @ even before "symbols"
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "look at symbols here"
            ),
            "look @ symbols here"
        )
    }

    func testPlainTextUntouched() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("Here is a sentence."),
            "Here is a sentence."
        )
    }

    func testBareAtEmail() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "che at gmail.com"
            ),
            "che@gmail.com"
        )
    }

    func testBareAtPrefix() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "at computer run it"
            ),
            "@ computer run it"
        )
    }

    func testBareAtMidCommand() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "pbpaste | at fix this"
            ),
            "pbpaste | @ fix this"
        )
    }
}

// MARK: - Extended symbol rules

final class SymbolRulesTests: XCTestCase {

    // MARK: Punctuation

    func testPunctuation() {
        // period alias for dot (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("file period txt"),
            "file.txt"
        )
        // comma (after)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("hi comma there"),
            "hi, there"
        )
        // comma with transcriber artifacts
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("ls, comma. foo"),
            "ls, foo"
        )
        // colon (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("key colon value"),
            "key:value"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("key, colon. value"),
            "key:value"
        )
        // semicolon (after)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("echo a semicolon echo b"),
            "echo a; echo b"
        )
        // semi colon alias
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("x semi colon y"),
            "x; y"
        )
        // bang (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("sudo bang"),
            "sudo!"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("run, exclamation mark. now"),
            "run!now"
        )
    }

    // MARK: Quotes and ticks

    func testQuotesAndTicks() {
        // double quote (tight): say "space" to
        // separate, e.g. "echo space quote hello quote"
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "echo space double quote hello double quote"
            ),
            #"echo "hello""#
        )
        // bare "quote" -> double quote
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("echo quote hello quote"),
            #"echo"hello""#
        )
        // single quote (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "it single quote s fine"
            ),
            "it's fine"
        )
        // apostrophe alias
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("don apostrophe t"),
            "don't"
        )
        // single quote is not double quote
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("single quote"),
            "'"
        )
        // backtick (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "backtick ls backtick"
            ),
            "`ls`"
        )
        // back tick alias
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("back tick cmd back tick"),
            "`cmd`"
        )
    }

    // MARK: Brackets

    func testBrackets() {
        // parentheses
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "open paren a comma b close paren"
            ),
            "(a, b)"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "open parenthesis x close parenthesis"
            ),
            "(x)"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "left parenthesis y right parenthesis"
            ),
            "(y)"
        )
        // square brackets
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "arr open bracket 0 close bracket"
            ),
            "arr[0]"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "left bracket x right bracket"
            ),
            "[x]"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "open square bracket a close square bracket"
            ),
            "[a]"
        )
        // curly braces
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "open brace x close brace"
            ),
            "{x}"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "left brace y right brace"
            ),
            "{y}"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "open curly brace z close curly brace"
            ),
            "{z}"
        )
        // with transcriber punctuation
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "open paren, a close paren."
            ),
            "(a)"
        )
    }

    // MARK: Comparison and angle brackets

    func testAngleBracketsAndComparisons() {
        // less than / greater than (around)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("a less than b"),
            "a < b"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("a greater than b"),
            "a > b"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "left angle bracket T right angle bracket"
            ),
            "< T >"
        )
    }

    // MARK: Redirects

    func testRedirects() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "cat file redirect out out dot txt"
            ),
            "cat file > out.txt"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "sort redirect in data dot txt"
            ),
            "sort < data.txt"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "input redirect data dot csv"
            ),
            "< data.csv"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "output redirect results dot log"
            ),
            "> results.log"
        )
        // append redirect (around, single >>)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "echo hi append redirect log dot txt"
            ),
            "echo hi >> log.txt"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "echo hi redirect append log dot txt"
            ),
            "echo hi >> log.txt"
        )
        // "greater than greater than" -> single >>
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "echo hi greater than greater than log"
            ),
            "echo hi >> log"
        )
    }

    // MARK: Logical operators

    func testLogicalOperators() {
        // pipe / vertical bar alias (around)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("ls vertical bar grep foo"),
            "ls | grep foo"
        )
        // logical or (around)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("cmd1 or or cmd2"),
            "cmd1 || cmd2"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("a logical or b"),
            "a || b"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("x double pipe y"),
            "x || y"
        )
        // ampersand (around)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("cmd ampersand"),
            "cmd &"
        )
        // logical and (around)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("make and and make test"),
            "make && make test"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("a logical and b"),
            "a && b"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("x double ampersand y"),
            "x && y"
        )
        // bare "and" / "or" stay literal
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("fish and chips"),
            "fish and chips"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("this or that"),
            "this or that"
        )
    }

    // MARK: Equality operators

    func testEqualityOperators() {
        // equals (around)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("x equals 5"),
            "x = 5"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("x equal sign 5"),
            "x = 5"
        )
        // double equals (around)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("x double equals y"),
            "x == y"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("x equals equals y"),
            "x == y"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("a equal equal b"),
            "a == b"
        )
        // not equals (produces != not ! =)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("if not equals then"),
            "if != then"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("if bang equals then"),
            "if != then"
        )
        // with transcriber punctuation
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "x, double equals. y"
            ),
            "x == y"
        )
    }

    // MARK: Misc symbols

    func testMiscSymbols() {
        // hash (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("hash comment"),
            "#comment"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("hash sign note"),
            "#note"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("pound sign 1"),
            "#1"
        )
        // dollar (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "dollar sign open paren x close paren"
            ),
            "$(x)"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("echo space dollar home"),
            "echo $home"
        )
        // percent (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("100 percent done"),
            "100%done"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("percent sign d"),
            "%d"
        )
        // caret (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("x caret 2"),
            "x^2"
        )
        // asterisk / star (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("star dot swift"),
            "*.swift"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("asterisk dot py"),
            "*.py"
        )
        // plus (around)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("a plus b"),
            "a + b"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("x plus sign y"),
            "x + y"
        )
        // minus / hyphen aliases for dash (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("one minus two"),
            "1-2"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("apple hyphen program"),
            "apple-program"
        )
        // double dash alias
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "run double dash verbose"
            ),
            "run --verbose"
        )
        // tilde (tight)
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "tilde slash dot config"
            ),
            "~/.config"
        )
    }

    // MARK: Contract examples (verbatim)

    func testContractExamples() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "ls space dash la pipe grep foo"
            ),
            "ls -la | grep foo"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "cat file dot txt redirect out out dot txt"
            ),
            "cat file.txt > out.txt"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "make and and make test"
            ),
            "make && make test"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "echo space dollar sign home"
            ),
            "echo $home"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("x double equals y"),
            "x == y"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "open paren a comma b close paren"
            ),
            "(a, b)"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "tilde slash dot config"
            ),
            "~/.config"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "if bang equals then"
            ),
            "if != then"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("star dot swift"),
            "*.swift"
        )
    }
}

final class DigitWordTests: XCTestCase {
    func testSingleDigitWord() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("one"),
            "1"
        )
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("Zero"),
            "0"
        )
    }

    func testConsecutiveDigitWords() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "one two three"
            ),
            "123"
        )
    }

    func testAllDigits() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "one two three four five"
                    + " six seven eight nine zero"
            ),
            "1234567890"
        )
    }

    func testMixedWithText() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "port one two three four"
            ),
            "port 1234"
        )
    }

    func testCaseInsensitive() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "One Two Three"
            ),
            "123"
        )
    }

    func testTwelveUntouched() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("twelve"),
            "twelve"
        )
    }

    func testCommasBetweenDigits() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "One, Two, Three"
            ),
            "123"
        )
    }

    func testDigitWordsWithDot() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "one dot two dot three"
            ),
            "1.2.3"
        )
    }

    func testSeparateRunsPreserveText() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "one two buckle three four"
            ),
            "12 buckle 34"
        )
    }

    func testDigitWordInLargerWord() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols("someone"),
            "someone"
        )
    }

    func testDashDigit() {
        XCTAssertEqual(
            VoiceCommands.replaceSymbols(
                "dash one"
            ),
            "-1"
        )
    }
}

final class JoinerTests: XCTestCase {
    func testSpaceAfterSentencePunctuation() {
        XCTAssertEqual(TextInjector.joiner(previous: ".", next: "I wish"), " ")
        XCTAssertEqual(TextInjector.joiner(previous: "!", next: "then"), " ")
        XCTAssertEqual(
            TextInjector.joiner(previous: "?", next: "42 things"),
            " "
        )
    }

    func testSpaceAfterWordCharacter() {
        XCTAssertEqual(
            TextInjector.joiner(
                previous: "e", next: "And"
            ), " "
        )
        XCTAssertEqual(
            TextInjector.joiner(
                previous: "3", next: "things"
            ), " "
        )
        XCTAssertEqual(
            TextInjector.joiner(
                previous: "s", next: "42"
            ), " "
        )
    }

    func testNoSpaceOtherwise() {
        XCTAssertEqual(TextInjector.joiner(previous: nil, next: "hello"), "")
        XCTAssertEqual(TextInjector.joiner(previous: "/", next: "main"), "")
        XCTAssertEqual(
            TextInjector.joiner(previous: "@", next: "gmail.com"),
            ""
        )
        XCTAssertEqual(TextInjector.joiner(previous: " ", next: "word"), "")
        XCTAssertEqual(TextInjector.joiner(previous: ".", next: "| grep"), "")
    }
}

final class SecureInputTests: XCTestCase {
    func testWarningReflectsCurrentSecureInputState() throws {
        guard !IsSecureEventInputEnabled() else {
            throw XCTSkip(
                "Secure input is controlled by another process"
            )
        }

        XCTAssertNil(TextInjector.secureInputWarning())

        EnableSecureEventInput()
        defer { DisableSecureEventInput() }
        XCTAssertEqual(
            TextInjector.secureInputWarning(),
            "⚠ secure input is on, another"
                + " app is blocking injected keystrokes"
        )
    }
}

final class PaddingTests: XCTestCase {
    func testShortAudioPadded() {
        let audio = [Float](repeating: 0.5, count: 8_000)
        let padded = MLXTranscriber.padded(audio)
        XCTAssertEqual(padded.count, MLXTranscriber.minSamples)
        XCTAssertEqual(Array(padded.prefix(8_000)), audio)
        XCTAssertTrue(
            padded.suffix(from: 8_000).allSatisfy { $0 == 0 }
        )
    }

    func testLongAudioPreservesEverySample() {
        let audio = (0..<32_000).map { Float($0) / 32_000 }
        XCTAssertEqual(MLXTranscriber.padded(audio), audio)
    }
}

final class SanitizeTests: XCTestCase {
    func testStripsNonSpeechTokens() {
        XCTAssertEqual(MLXTranscriber.sanitize("[BLANK_AUDIO]"), "")
        XCTAssertEqual(
            MLXTranscriber.sanitize(
                "(silence) hello <|endoftext|>"
            ),
            "hello"
        )
        XCTAssertEqual(
            MLXTranscriber.sanitize(
                "*background noise* send it [MUSIC]"
            ),
            "send it"
        )
    }

    func testLegitimateBracketedTextIsPreserved() {
        XCTAssertEqual(
            MLXTranscriber.sanitize(
                "Use [weak self] in Swift and call foo(bar)"
            ),
            "Use [weak self] in Swift and call foo(bar)"
        )
    }

    func testCollapsesWhitespace() {
        XCTAssertEqual(
            MLXTranscriber.sanitize("  hello   world \n"),
            "hello world"
        )
    }

    func testPlainTextUntouched() {
        XCTAssertEqual(MLXTranscriber.sanitize("hello world"), "hello world")
    }
}

final class RegistryTests: XCTestCase {
    func testIDsAreUnique() {
        let ids = Registry.all.map(\.id)

        XCTAssertEqual(ids.count, Set(ids).count)
    }

    func testPhysicalMemorySelectsExactCuratedTier() {
        let gibibyte: UInt64 = 1_024 * 1_024 * 1_024
        let cases: [(UInt64, String, CuratedTier)] = [
            (0, "whisper-base.en", .small),
            (16 * gibibyte - 1, "whisper-base.en", .small),
            (
                16 * gibibyte,
                "parakeet-tdt-0.6b-v3-bf16",
                .medium
            ),
            (
                32 * gibibyte - 1,
                "parakeet-tdt-0.6b-v3-bf16",
                .medium
            ),
            (32 * gibibyte, "cohere-transcribe-8bit", .large),
            (64 * gibibyte, "cohere-transcribe-8bit", .large),
        ]

        for (physicalMemoryBytes, expectedID, expectedTier) in cases {
            let selection = Registry.defaultSelection(
                physicalMemoryBytes: physicalMemoryBytes
            )

            XCTAssertEqual(selection.id, expectedID)
            XCTAssertEqual(selection.curatedTier, expectedTier)
        }
    }

    func testExistingPersistenceIDsStillResolve() {
        let existingIDs = [
            "whisper-base.en",
            "whisper-small.en",
            "whisper-large-v3-turbo",
            "parakeet-tdt-0.6b-v3-bf16",
            "cohere-transcribe-8bit",
            "cohere-transcribe-4bit",
        ]

        XCTAssertEqual(
            existingIDs.map { Registry.find($0)?.id },
            existingIDs.map(Optional.some)
        )
        XCTAssertNil(Registry.find("nope"))
    }

    func testParakeetPublishesItsSupportedLanguages() throws {
        let spec = try model("parakeet-tdt-0.6b-v3-bf16")

        XCTAssertEqual(spec.languages.count, 25)
        XCTAssertTrue(spec.languages.contains("bg"))
        XCTAssertTrue(spec.languages.contains("uk"))
        XCTAssertEqual(spec.languageLabel, "Multilingual (25 languages)")
        XCTAssertNotEqual(spec.languageLabel, "Multilingual")
        XCTAssertEqual(spec.fullLanguageLabel, languageNames(spec.languages))
        XCTAssertTrue(spec.fullLanguageLabel.contains(languageName("bg")))
        XCTAssertTrue(spec.fullLanguageLabel.contains(languageName("uk")))
    }

    func testWhisperTurboPublishesItsSupportedLanguages() throws {
        let spec = try model("whisper-large-v3-turbo")

        XCTAssertEqual(spec.languages.count, 100)
        XCTAssertTrue(spec.languages.contains("en"))
        XCTAssertTrue(spec.languages.contains("yue"))
        XCTAssertEqual(
            spec.languageLabel,
            "Multilingual (100 languages)"
        )
        XCTAssertNotEqual(spec.languageLabel, "Multilingual")
        XCTAssertEqual(spec.fullLanguageLabel, languageNames(spec.languages))
        XCTAssertTrue(spec.fullLanguageLabel.contains(languageName("en")))
        XCTAssertTrue(spec.fullLanguageLabel.contains(languageName("yue")))
    }

    func testCohereModelsClaimOnlyCurrentlyUsableEnglish() throws {
        for id in ["cohere-transcribe-8bit", "cohere-transcribe-4bit"] {
            let spec = try model(id)
            let english = languageName("en")

            XCTAssertEqual(spec.languages, ["en"])
            XCTAssertEqual(spec.languageLabel, english)
            XCTAssertEqual(spec.fullLanguageLabel, english)
            XCTAssertNotEqual(spec.languageLabel, "Multilingual")
        }
    }

    private func model(
        _ id: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> ModelSpec {
        try XCTUnwrap(
            Registry.all.first { $0.id == id },
            "Missing registered model \(id)",
            file: file,
            line: line
        )
    }

    private func languageNames(_ codes: [String]) -> String {
        codes.map(languageName).joined(separator: ", ")
    }

    private func languageName(_ code: String) -> String {
        Locale.autoupdatingCurrent.localizedString(
            forLanguageCode: code
        ) ?? code
    }
}
