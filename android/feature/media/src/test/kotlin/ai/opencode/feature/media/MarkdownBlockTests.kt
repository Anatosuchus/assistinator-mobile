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
        val highlighted = SyntaxHighlighter.highlight(source, null, palette)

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
            null to "print(\"hi there\") # note",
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
}
