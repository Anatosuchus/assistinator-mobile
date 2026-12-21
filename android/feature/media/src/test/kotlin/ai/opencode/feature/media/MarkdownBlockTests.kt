package ai.opencode.feature.media

import ai.opencode.server.ClientCoreBridge
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.AnnotatedString
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test

class MarkdownBlockTests {
    private val palette = SyntaxHighlighter.Palette(
        keyword = Color.Red, string = Color.Green, number = Color.Blue, comment = Color.Gray, type = Color.Magenta,
    )

    private fun coloredWords(highlighted: AnnotatedString): List<String> =
        highlighted.spanStyles.sortedBy { it.start }.filter { it.item.color != Color.Unspecified }
            .map { highlighted.text.substring(it.start, it.end) }

    @Test fun highlightingPreservesTextAndColorsKeywords() {
        val source = "// add\nfunc add(a: Int) -> Int { return a + 1 }"
        val highlighted = SyntaxHighlighter.highlight(source, "swift", palette)

        assertEquals(source, highlighted.text)
        val coloredWords = coloredWords(highlighted)
        assertTrue(coloredWords.contains("func"))
        assertTrue(coloredWords.contains("return"))
        assertTrue(coloredWords.contains("Int"))
        assertTrue(coloredWords.contains("// add"))
        assertTrue(coloredWords.contains("1"))
    }

    @Test fun highlightingHandlesStringsAndUnknownLanguage() {
        val source = "print(\"hi there\") # note"
        val highlighted = SyntaxHighlighter.highlight(source, "unknown", palette)

        assertEquals(source, highlighted.text)
        val coloredWords = coloredWords(highlighted)
        assertTrue(coloredWords.contains("\"hi there\""))
        assertTrue(coloredWords.contains("# note"))
    }

    /** Each case in turn. */
    @Test fun highlightingKeepsUnicodeAndPartialTokenBoundaries() {
        val cases = listOf(
            Triple("swift", "🧑🏽‍💻 let café = \"e\u0301 🐈\" // τέλος\nreturn café", listOf("let", "\"e\u0301 🐈\"", "// τέλος", "return")),
            Triple("typescript", "const café = 'it\\'s 🐈'; /* 注釈 */ return 42", listOf("const", "'it\\'s 🐈'", "/* 注釈 */", "return", "42")),
            Triple("python", "def résumé():\n  return '👋' # 끝", listOf("def", "return", "'👋'", "# 끝")),
            Triple("swift", "let value = \"unfinished 🐈", listOf("let", "\"unfinished 🐈")),
            Triple("swift", "", emptyList()),
        )
        for ((language, source, tokens) in cases) {
            val highlighted = SyntaxHighlighter.highlight(source, language, palette)
            assertEquals(source, highlighted.text)
            assertEquals(source, tokens, coloredWords(highlighted))
        }
    }

    @Test fun productionHighlightingMatchesNativeByteOffsets() {
        val required = System.getProperty("opencode.requireNativeCore")?.equals("true", ignoreCase = true) == true
        if (required) assertTrue("opencode.requireNativeCore=true but native core is unavailable", ClientCoreBridge.isNativeAvailable)
        else assumeTrue("Native libopencode_core.so not loaded; skipping highlighting parity", ClientCoreBridge.isNativeAvailable)
        val cases = listOf(
            "swift" to "// add\nfunc add(a: Int) -> Int { return a + 1 }",
            "swift" to "🧑🏽‍💻 let café = \"e\u0301 🐈\" // τέλος\nreturn café",
            "typescript" to "const café = 'it\\'s 🐈'; /* 注釈 */ return 42",
            "python" to "def résumé():\n  return '👋' # 끝",
            "kotlin" to "val x = 42 // comment\nval s = \"hi\"",
            "rust" to "fn main() { let x = 1; // note\n}",
            "unknown" to "print(\"hi there\") # note",
        )
        for ((language, source) in cases) {
            val native = ClientCoreBridge.highlightCode(source, language)
            assertTrue("highlightCode returned null for $language/$source", native != null)
            val bytes = source.toByteArray(Charsets.UTF_8)
            fun utf16At(byteOffset: Int): Int = String(bytes, 0, byteOffset, Charsets.UTF_8).length
            val expected = native!!.tokens.map {
                SyntaxHighlighter.Token(utf16At(it.start), utf16At(it.end), SyntaxHighlighter.TokenKind.valueOf(it.kind))
            }
            assertEquals("tokens for $language", expected, SyntaxHighlighter.tokens(source, language))
            val incremental = SyntaxHighlighter.highlightIncremental(source, language, previous = null)
            assertEquals("incremental tokens for $language", expected, incremental.tokens)
            val applied = ArrayList<SyntaxHighlighter.Token>()
            SyntaxHighlighter.applyHighlighting(source, language = language) { start, end, kind ->
                applied += SyntaxHighlighter.Token(start, end, kind)
            }
            assertEquals("applied tokens for $language", expected, applied)
        }
    }

    @Test fun diffPreviewMatchesNativeCoreIncludingCrlfAndLimits() {
        val required = System.getProperty("opencode.requireNativeCore")?.equals("true", ignoreCase = true) == true
        if (required) assertTrue("opencode.requireNativeCore=true but native core is unavailable", ClientCoreBridge.isNativeAvailable)
        else assumeTrue("Native libopencode_core.so not loaded; skipping diff preview parity", ClientCoreBridge.isNativeAvailable)
        val patch = listOf(
            "Index: src/App.kt",
            "===================================================================",
            "--- a/src/App.kt\t2026-01-01",
            "+++ b/src/App.kt\t2026-01-02",
            "   ",
            "   ",
            "@@ -1,3 +1,3 @@",
            " fun greet() {",
            "-    println(\"old\")",
            "+    println(\"new\")",
            " }",
            "",
            "\\ No newline at end of file",
        ).joinToString("\r\n") + "\r\n"
        for (limit in listOf(0, 2, 60, Int.MAX_VALUE)) {
            val native = ClientCoreBridge.diffPreviewLines(patch, limit)?.map { line ->
                DiffPreviewLines.Line(
                    when (line.kind) {
                        "Added" -> DiffPreviewLines.Kind.Added
                        "Removed" -> DiffPreviewLines.Kind.Removed
                        "Hunk" -> DiffPreviewLines.Kind.Hunk
                        else -> DiffPreviewLines.Kind.Context
                    },
                    line.text,
                )
            }
            assertEquals("limit=$limit", native, DiffPreviewLines.lines(patch, limit))
            assertEquals("fallback limit=$limit", native, DiffPreviewLines.linesKotlin(patch, limit))
        }
    }


    private fun requireNativeCore() {
        val required = System.getProperty("opencode.requireNativeCore")?.equals("true", ignoreCase = true) == true
        if (required) assertTrue("opencode.requireNativeCore=true but native core is unavailable", ClientCoreBridge.isNativeAvailable)
        else assumeTrue("Native libopencode_core.so not loaded; skipping native parity case", ClientCoreBridge.isNativeAvailable)
    }

    private fun nativeTokens(source: String, language: String?): List<SyntaxHighlighter.Token> {
        val native = ClientCoreBridge.highlightCode(source, language)
        assertTrue("highlightCode returned null for $language/$source", native != null)
        val bytes = source.toByteArray(Charsets.UTF_8)
        fun utf16At(byteOffset: Int): Int = String(bytes, 0, byteOffset, Charsets.UTF_8).length
        return native!!.tokens.map {
            SyntaxHighlighter.Token(utf16At(it.start), utf16At(it.end), SyntaxHighlighter.TokenKind.valueOf(it.kind))
        }
    }

    @Test fun plainTextFenceLanguagesMatchIos() {
        val plain = listOf(
            null, "", "   ", "text", "TEXT", "txt", "plaintext", "plain",
            "none", "nohighlight", "no-highlight", "raw", "ascii", "output",
            "log", "md", "markdown", "mdx", "csv", "tsv", "rtf",
            "text title=\"draft.txt\"",
        )
        val source = """
            Here's what is going on:
            1. There are dozens and dozens of agents.
            2. If Claude Code says "hi", it's still plain text. # not a comment
        """.trimIndent()
        for (language in plain) {
            assertTrue("expected plain: $language", SyntaxHighlighter.isPlainText(language))
            assertTrue("tokens for $language", SyntaxHighlighter.tokens(source, language).isEmpty())
            assertTrue(
                "incremental tokens for $language",
                SyntaxHighlighter.highlightIncremental(source, language, previous = null).tokens.isEmpty(),
            )
            val applied = ArrayList<SyntaxHighlighter.Token>()
            SyntaxHighlighter.applyHighlighting(source, language = language) { start, end, kind ->
                applied += SyntaxHighlighter.Token(start, end, kind)
            }
            assertTrue("applied tokens for $language", applied.isEmpty())
        }
        for (language in listOf("swift", "textual", "plaintextish", "unknown")) {
            assertTrue("expected code: $language", !SyntaxHighlighter.isPlainText(language))
        }
        val swift = SyntaxHighlighter.highlight("let x = 1", "swift title=\"App.swift\"", palette)
        assertEquals(listOf("let", "1"), coloredWords(swift))
    }

    @Test fun highlightingSlicesUtf8BudgetBeforeNativeAndUsesNativeWithinCustomBudget() {
        requireNativeCore()
        val nested = "/* outer /* inner */ still */ let x = 1\n"
        val nestedBytes = nested.toByteArray(Charsets.UTF_8).size
        assertEquals(
            "custom UTF-8 budget uses Rust on the sliced prefix",
            nativeTokens(nested, "rust"),
            SyntaxHighlighter.tokens(nested, "rust", maxUTF8Bytes = nestedBytes),
        )

        val line = "let a = 1 // 🦊\n"
        val lineBytes = line.toByteArray(Charsets.UTF_8).size
        val source = line.repeat(8_000)
        val budget = SyntaxHighlighter.maxHighlightedUTF8Bytes
        assertTrue("fixture UTF-8 bytes exceed budget", source.toByteArray(Charsets.UTF_8).size > budget)
        assertTrue("fixture UTF-16 units stay below budget", source.length <= budget)
        val fullLines = budget / lineBytes
        val expectedPrefix = line.repeat(fullLines)
        val prefixBytes = expectedPrefix.toByteArray(Charsets.UTF_8).size
        assertEquals(nativeTokens(expectedPrefix, "swift"), SyntaxHighlighter.tokens(source, "swift", maxUTF8Bytes = budget))
        val safe = SyntaxHighlighter.highlightWithSafePrefix(source, "swift", maxUTF8Bytes = budget)
        assertEquals(prefixBytes, safe.safePrefixUTF8Count)
        assertEquals(nativeTokens(expectedPrefix, "swift"), safe.safePrefixTokens)

        val twoLines = line.repeat(2)
        val twoLinesBytes = twoLines.toByteArray(Charsets.UTF_8).size
        val threeLines = line.repeat(3)
        assertEquals(
            "multibyte suffix starts a new line before the budget",
            SyntaxHighlighter.tokens(twoLines, "swift", maxUTF8Bytes = twoLinesBytes),
            SyntaxHighlighter.tokens(threeLines, "swift", maxUTF8Bytes = twoLinesBytes + 2),
        )
        val applied = ArrayList<SyntaxHighlighter.Token>()
        SyntaxHighlighter.applyHighlighting(threeLines, maxUTF8Bytes = twoLinesBytes + 2, language = "swift") { start, end, kind ->
            applied += SyntaxHighlighter.Token(start, end, kind)
        }
        assertEquals(
            "applyHighlighting uses the same UTF-8 slice",
            SyntaxHighlighter.tokens(twoLines, "swift", maxUTF8Bytes = twoLinesBytes),
            applied,
        )
    }

    @Test fun incrementalHighlightingReusesPreviousSafeTokensAndRunsRustOnlyOnBudgetedSuffix() {
        val prefix = "let a = 1\n"
        val suffix = "/* outer /* inner */ still */ let x = 1\n"
        val code = prefix + suffix
        val sentinel = SyntaxHighlighter.Token(0, 1, SyntaxHighlighter.TokenKind.Comment)
        val sentinelResult = SyntaxHighlighter.highlightIncremental(
            code,
            "rust",
            previous = SyntaxHighlighter.Previous(prefix, prefix.toByteArray(Charsets.UTF_8).size, listOf(sentinel)),
        )
        assertEquals("previous safe prefix tokens must be reused", sentinel, sentinelResult.tokens.first())
        assertTrue("suffix tokens must follow reused prefix", sentinelResult.tokens.size > 1)

        requireNativeCore()
        val totalBytes = code.toByteArray(Charsets.UTF_8).size
        val first = SyntaxHighlighter.highlightIncremental(prefix, "rust", maxUTF8Bytes = totalBytes, previous = null)
        val second = SyntaxHighlighter.highlightIncremental(
            code,
            "rust",
            maxUTF8Bytes = totalBytes,
            previous = SyntaxHighlighter.Previous(prefix, first.safePrefixUTF8Count, first.safePrefixTokens),
        )
        val expectedSuffix = nativeTokens(suffix, "rust")
        val prefixTokens = first.safePrefixTokens
        val shiftedSuffix = expectedSuffix.map {
            it.copy(start = it.start + prefix.length, end = it.end + prefix.length)
        }
        assertEquals(prefixTokens + shiftedSuffix, second.tokens)

        val longer = code + suffix
        val limited = SyntaxHighlighter.highlightIncremental(
            longer,
            "rust",
            maxUTF8Bytes = totalBytes,
            previous = SyntaxHighlighter.Previous(prefix, first.safePrefixUTF8Count, first.safePrefixTokens),
        )
        assertEquals(prefixTokens + shiftedSuffix, limited.tokens)
        assertEquals(totalBytes, limited.safePrefixUTF8Count)
    }

}
