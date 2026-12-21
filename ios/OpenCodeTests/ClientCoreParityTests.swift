import Foundation
import SwiftUI
import Testing
@testable import OpenCode

/// Differential parity tests comparing Swift implementations against the optional
/// Rust `opencode_core` XCFramework (`anomalyco/client-core-rs`) when linked
/// via `USE_CLIENT_CORE_RS=1`.
///
/// When `OpenCodeCore` is not linked (default builds), `OpenCodeCoreBridge.isAvailable`
/// is `false` and each test exits cleanly so non-Rust builds stay green.
@MainActor
struct ClientCoreParityTests {
  /// In a Rust-enabled build the bridge must be available; in a non-Rust build it must be absent.
  private func requireRust() throws -> Bool {
    if OpenCodeCoreBridge.expectsClientCore {
      try #require(OpenCodeCoreBridge.isAvailable, "OpenCodeCore must be available in a Rust-enabled build")
      return true
    }
    try #require(!OpenCodeCoreBridge.isAvailable, "OpenCodeCore unexpectedly available in a non-Rust build")
    return false
  }

  @Test func clientCoreAvailabilityMatchesBuildConfiguration() {
    if OpenCodeCoreBridge.expectsClientCore {
      #expect(OpenCodeCoreBridge.isAvailable, "Rust-enabled build must link an ABI-compatible OpenCodeCore")
    } else {
      #expect(!OpenCodeCoreBridge.isAvailable, "Non-Rust build must not report OpenCodeCore available")
    }
  }

  @Test func directConnectRejectsNonCanonicalFormsInEveryMode() {
    let rejected = [
      "https://box.example/auth/connect/abc/",
      "https://box.example/auth/connect/abc//",
      "https://box.example/auth/connect/abc?utm_source=slack&fbclid=123",
      "https://box.example/auth/connect/abc?",
      "https://box.example/auth/connect/abc/?ref=messages&si=abc&s=1&gclid=g&igsh=i",
      "https://box.example/auth/connect/abc#frag",
      "https://box.example/auth/connect/abc?next=/",
    ]
    for input in rejected {
      #expect(OpenCodePairingLink.decode(input) == nil, "production should reject \(input)")
      if OpenCodeCoreBridge.expectsClientCore {
        #expect(OpenCodeCoreBridge.parsePairingLink(input) == nil, "raw bridge should reject \(input)")
      }
    }
  }

  // MARK: - Pairing Links

  @Test func pairingLinkParity() throws {
    guard try requireRust() else { return }

    let pairPayload = "eyJjb2RlIjoiQWIzX3gtOVEiLCJ1cmxzIjpbImh0dHBzOi8vYm94LmV4YW1wbGUiLCJodHRwOi8vMTkyLjE2OC4xLjEwOjQwOTYiXSwibmFtZSI6IiBBbm9tYWx5IEJveCAifQ"

    // Accepted cases: all 4 routes, path-segment codes, /pair/, literal '+' vs %20
    let accepted: [(name: String, input: String, code: String, urls: [String], linkName: String?)] = [
      (
        "json_basic",
        #"{"code":"abc","urls":["https://box.example"]}"#,
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "direct_connect",
        "https://box.example/auth/connect/Ab3_x-9Q",
        "Ab3_x-9Q",
        ["https://box.example"],
        nil
      ),
      (
        "pair_page_trailing_slash",
        "https://opencode.ai/pair/#\(pairPayload)",
        "Ab3_x-9Q",
        ["https://box.example", "http://192.168.1.10:4096"],
        "Anomaly Box"
      ),
      (
        "deeplink_opencode_pair",
        "opencode://pair?code=abc&url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_opencode_connect",
        "opencode://connect?code=abc&url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_opencode_ios_pair",
        "opencode-ios://pair?code=abc&url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_opencode_ios_connect",
        "opencode-ios://connect?code=abc&url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_path_code_pair",
        "opencode-ios://pair/abc?url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_path_code_connect",
        "opencode://connect/abc?url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_path_and_matching_query_code",
        "opencode-ios://pair/abc?code=abc&url=https://box.example",
        "abc",
        ["https://box.example"],
        nil
      ),
      (
        "deeplink_literal_plus_preserved",
        "opencode-ios://pair?code=abc&url=https://box.example&name=Anomaly+Box",
        "abc",
        ["https://box.example"],
        "Anomaly+Box"
      ),
      (
        "deeplink_percent20_space",
        "opencode-ios://pair?code=abc&url=https://box.example&name=Anomaly%20Box",
        "abc",
        ["https://box.example"],
        "Anomaly Box"
      ),
    ]

    for c in accepted {
      let rust = OpenCodeCoreBridge.parsePairingLink(c.input)
      let swift = OpenCodePairingLink.decode(c.input)
      #expect(rust != nil, "Rust should accept \(c.name)")
      #expect(swift != nil, "Swift should accept \(c.name)")
      if let rust, let swift {
        #expect(rust.code == c.code, "\(c.name) rust code")
        #expect(rust.urls == c.urls, "\(c.name) rust urls")
        #expect(rust.name == c.linkName, "\(c.name) rust name")
        #expect(swift.code == rust.code, "\(c.name) swift/rust code parity")
        #expect(swift.candidateOrigins == rust.urls, "\(c.name) swift/rust urls parity")
        #expect(swift.name == rust.name, "\(c.name) swift/rust name parity")
      }
    }

    // Rejected cases: strict query allowlist, empty segments, fragments, bad slashes, schemeless URLs, whitespace code
    let rejected: [(name: String, input: String)] = [
      ("deeplink_unknown_param_label", "opencode-ios://pair?code=abc&url=https://box.example&name=A&label=B"),
      ("deeplink_password_param", "opencode://pair?code=abc&url=https://box.example&password=pw"),
      ("deeplink_token_param", "opencode://pair?code=abc&url=https://box.example&token=tok"),
      ("deeplink_empty_segment_double_amp", "opencode-ios://pair?code=abc&&url=https://box.example"),
      ("deeplink_leading_amp", "opencode://pair?&code=abc&url=https://box.example"),
      ("deeplink_trailing_amp", "opencode://pair?code=abc&url=https://box.example&"),
      ("deeplink_empty_fragment", "opencode-ios://pair?code=abc&url=https://box.example#"),
      ("deeplink_mismatched_path_query_code", "opencode-ios://pair/abc?code=xyz&url=https://box.example"),
      ("deeplink_empty_urls_array", "opencode://pair?code=abc&url=https://box.example&urls=%5B%5D"),
      ("pair_page_double_slash", "https://opencode.ai/pair//#\(pairPayload)"),
      ("json_double_trailing_slash", #"{"code":"abc","urls":["https://box.example//"]}"#),
      ("json_code_with_spaces", #"{"code":" abc ","urls":["https://box.example"]}"#),
      ("json_url_missing_scheme", #"{"code":"abc","urls":["box.example:4096"]}"#),
      ("direct_trailing_slash", "https://box.example/auth/connect/abc/"),
      ("direct_double_trailing_slash", "https://box.example/auth/connect/abc//"),
      ("direct_query_tracking", "https://box.example/auth/connect/abc?utm_source=slack&fbclid=123"),
      ("direct_bare_query", "https://box.example/auth/connect/abc?"),
      ("direct_query_trailing_slash", "https://box.example/auth/connect/abc/?ref=messages"),
      ("direct_fragment", "https://box.example/auth/connect/abc#frag"),
      ("direct_unknown_query", "https://box.example/auth/connect/abc?next=/"),
    ]

    for c in rejected {
      #expect(OpenCodeCoreBridge.parsePairingLink(c.input) == nil, "Rust should reject \(c.name)")
      #expect(OpenCodePairingLink.decode(c.input) == nil, "Swift should reject \(c.name)")
    }

    // Raw bridge and production must agree on strict direct-connect negatives while
    // production keeps native name sanitation over the core result.
    for input in [
      "https://box.example/auth/connect/abc/",
      "https://box.example/auth/connect/abc?utm_source=slack&fbclid=123",
      "https://box.example/auth/connect/abc?",
      "https://box.example/auth/connect/abc#frag",
    ] {
      #expect(OpenCodeCoreBridge.parsePairingLink(input) == nil, "raw bridge accepts \(input)")
      #expect(OpenCodePairingLink.decode(input) == nil, "production accepts \(input)")
    }
    let dirtyNamePayload = #"{"code":"abc","urls":["https://box.example"],"name":"\u202eWork\n\tMac\u200f"}"#
    let rawDirty = try #require(OpenCodeCoreBridge.parsePairingLink(dirtyNamePayload))
    let sanitized = try #require(OpenCodePairingLink.decode(dirtyNamePayload))
    #expect(rawDirty.name == "\u{202E}Work\n\tMac\u{200F}")
    #expect(sanitized.name == "Work Mac")
  }

  // MARK: - ATS / allowsInsecureHTTP & Route Classification

  @Test func allowsInsecureHTTPAndRouteParity() throws {
    guard try requireRust() else { return }

    let allowedHTTP = [
      "https://opencode.ai",
      "http://localhost:4096",
      "http://127.0.0.1:4096",
      "http://100.64.1.2:4096",
      "http://192.168.1.5:4096",
      "http://mybox:4096",
      "http://mybox.:4096",
      "http://mac.tail1234.ts.net:4096",
      "http://mac.local:4096",
      "http://box.netbird.cloud:4096",
      "http://box.netbird.selfhosted:4096",
      "http://ts.net",
      "http://home.arpa",
      "http://internal",
      "http://netbird.cloud",
      "http://netbird.selfhosted",
    ]
    for url in allowedHTTP {
      #expect(OpenCodeCoreBridge.allowsInsecureHttp(url) == true, "Expected allowsInsecureHttp=true for \(url)")
    }

    let disallowedHTTP = [
      "http://foo.netbird.evil.com",
      "http://foo.netbird.evil.com:4096",
      "http://opencode.ai",
      "http://8.8.8.8:4096",
      "http://[2001:db8::1]:4096",
    ]
    for url in disallowedHTTP {
      #expect(OpenCodeCoreBridge.allowsInsecureHttp(url) == false, "Expected allowsInsecureHttp=false for \(url)")
    }

    // Spoofed netbird domain must classify as internet, not localNetwork
    #expect(OpenCodeCoreBridge.classifyRoute("http://foo.netbird.evil.com:4096") == .internet)
    #expect(ConnectionRoute(url: "http://foo.netbird.evil.com:4096") == .internet)
    #expect(OpenCodeCoreBridge.classifyRoute("http://box.netbird.cloud:4096") == .localNetwork)
    #expect(OpenCodeCoreBridge.classifyRoute("http://box.netbird.selfhosted:4096") == .localNetwork)

    // Empty username in serverPersistenceID preserves leading pipe matching OpenCodeServer.persistenceID
    let emptyUserServer = OpenCodeServer(url: "http://localhost:4096", username: "", password: "")
    let rustEmptyPid = OpenCodeCoreBridge.serverPersistenceID(
      profileJson: #"{"url":"http://localhost:4096","username":""}"#
    )
    #expect(rustEmptyPid == emptyUserServer.persistenceID)
    #expect(rustEmptyPid == "|http://localhost:4096")
  }

  // MARK: - NetworkRetry

  private struct RetryDecisionPayload: Decodable, Equatable {
    let kind: String
    let delay_ms: UInt64?
    let wait_for_network: Bool?
  }

  private func evalRetry(_ json: String) -> RetryDecisionPayload? {
    guard let out = OpenCodeCoreBridge.evaluateRetry(requestJson: json),
          let data = out.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(RetryDecisionPayload.self, from: data)
  }

  @Test func networkRetryParity() throws {
    guard try requireRust() else { return }

    // DELETE and TRACE are unsafe (matching Rust RequestIdempotency::for_http_method)
    #expect(RequestIdempotency(method: "GET") == .idempotent)
    #expect(RequestIdempotency(method: "HEAD") == .idempotent)
    #expect(RequestIdempotency(method: "PUT") == .idempotent)
    #expect(RequestIdempotency(method: "OPTIONS") == .idempotent)
    #expect(RequestIdempotency(method: "DELETE") == .unsafe)
    #expect(RequestIdempotency(method: "TRACE") == .unsafe)
    #expect(RequestIdempotency(method: "POST") == .unsafe)
    #expect(RequestIdempotency(method: "PATCH") == .unsafe)

    // Unsafe method (e.g. DELETE/TRACE) gives up on interrupted transport, retries on not_sent
    let unsafeInterrupted = evalRetry(#"""
      {"policy":"request","idempotency":"unsafe","attempt":1,"elapsed_ms":0,"outcome":{"kind":"transport","failure":"interrupted"},"jitter_unit":1.0}
    """#)
    #expect(unsafeInterrupted?.kind == "give_up")

    let unsafeNotSent = evalRetry(#"""
      {"policy":"request","idempotency":"unsafe","attempt":1,"elapsed_ms":0,"outcome":{"kind":"transport","failure":"not_sent"},"jitter_unit":1.0}
    """#)
    #expect(unsafeNotSent?.kind == "retry")
    #expect(unsafeNotSent?.delay_ms == 1_000)

    // Retry window includes planned backoff delay (28_000 + 4_000 > 30_000 => give_up)
    let delayExceedsWindow = evalRetry(#"""
      {"policy":"request","idempotency":"idempotent","attempt":3,"elapsed_ms":28000,"outcome":{"kind":"transport","failure":"timed_out"},"jitter_unit":1.0}
    """#)
    #expect(delayExceedsWindow?.kind == "give_up")

    // Retry-After exceeding remaining retry window (26_000 + 5_000 > 30_000 => give_up)
    let retryAfterExceedsWindow = evalRetry(#"""
      {"policy":"request","idempotency":"unsafe","attempt":1,"elapsed_ms":26000,"outcome":{"kind":"http_status","status":429,"retry_after_ms":5000},"jitter_unit":0.5}
    """#)
    #expect(retryAfterExceedsWindow?.kind == "give_up")

    // Fits exactly within 30_000ms window (29_000 + 1_000 <= 30_000 => retry)
    let fitsWindow = evalRetry(#"""
      {"policy":"request","idempotency":"idempotent","attempt":1,"elapsed_ms":29000,"outcome":{"kind":"transport","failure":"timed_out"},"jitter_unit":1.0}
    """#)
    #expect(fitsWindow?.kind == "retry")
    #expect(fitsWindow?.delay_ms == 1_000)

    // Stream fast window is inclusive at exact 15_000ms boundary (capped at 2_000ms)
    let streamAt15s = evalRetry(#"""
      {"policy":"stream","idempotency":"idempotent","attempt":5,"elapsed_ms":15000,"outcome":{"kind":"transport","failure":"interrupted"},"jitter_unit":1.0}
    """#)
    #expect(streamAt15s?.kind == "retry")
    #expect(streamAt15s?.delay_ms == 2_000)

    // Strictly after 15s with slow_attempt=1 => 2_000 * 2^1 = 4_000ms (matching iOS EventStreamReconnect)
    let streamSlow1 = evalRetry(#"""
      {"policy":"stream","idempotency":"idempotent","attempt":6,"slow_attempt":1,"elapsed_ms":16000,"outcome":{"kind":"transport","failure":"interrupted"},"jitter_unit":1.0}
    """#)
    #expect(streamSlow1?.kind == "retry")
    #expect(streamSlow1?.delay_ms == 4_000)

    // slow_attempt=2 after fast window => 2_000 * 2^2 = 8_000ms
    let streamSlow2 = evalRetry(#"""
      {"policy":"stream","idempotency":"idempotent","attempt":11,"slow_attempt":2,"elapsed_ms":20000,"outcome":{"kind":"transport","failure":"interrupted"},"jitter_unit":1.0}
    """#)
    #expect(streamSlow2?.kind == "retry")
    #expect(streamSlow2?.delay_ms == 8_000)

    // Inside inclusive fast window, slow_attempt stays capped at 2_000ms
    let streamSlowInsideFast = evalRetry(#"""
      {"policy":"stream","idempotency":"idempotent","attempt":10,"slow_attempt":3,"elapsed_ms":15000,"outcome":{"kind":"transport","failure":"interrupted"},"jitter_unit":1.0}
    """#)
    #expect(streamSlowInsideFast?.kind == "retry")
    #expect(streamSlowInsideFast?.delay_ms == 2_000)

    // Offline short-circuit waits for network with delay_ms=0 while within window
    let offlineRetry = evalRetry(#"""
      {"policy":"request","idempotency":"idempotent","attempt":2,"elapsed_ms":29500,"offline":true,"outcome":{"kind":"transport","failure":"not_sent"},"jitter_unit":1.0}
    """#)
    #expect(offlineRetry?.kind == "retry")
    #expect(offlineRetry?.delay_ms == 0)
    #expect(offlineRetry?.wait_for_network == true)
  }

  // MARK: - MarkdownTailHeal (all 7 fixed cases)

  @Test func markdownTailHealParity() throws {
    guard try requireRust() else { return }

    let cases: [(name: String, input: String, expected: String)] = [
      ("reopened_italic_star", "*foo*bar*baz", "*foo*bar*baz*"),
      ("unclosed_single_star_italic", "hello *world", "hello *world*"),
      ("latex_paren_then_star", #"\(w^{*}\) and *next"#, #"\(w^{*}\) and *next*"#),
      ("dangling_bold_after_space", "Paragraph **", "Paragraph"),
      ("unclosed_bold_italic_triple_star", "***both", "***both***"),
      ("trailing_space_before_close", "hello **world ", "hello **world**"),
      ("double_underscore", "hello __bold", "hello __bold__"),
      ("basic_bold", "hello **bold", "hello **bold**"),
      ("unfinished_link", "see [docs](https://example", "see docs"),
      ("unfinished_image", "see ![img](https://example", "see "),
      ("utf8_bold", "Café **naïve", "Café **naïve**"),
      ("closed_bold_heading", "**Bold heading:** details", "**Bold heading:** details"),
      ("trailing_odd_backslash_bold", #"hello **bold\"#, #"hello **bold\\**"#),
      ("trailing_even_backslash_bold", #"hello **bold\\"#, #"hello **bold\\**"#),
      ("trailing_odd_backslash_spaces", #"hello **bold\   "#, #"hello **bold\\**"#),
      ("trailing_backslash_code", #"hello `code\"#, #"hello `code\`"#),
    ]

    for c in cases {
      let swift = MarkdownTailHeal.heal(c.input)
      let rust = OpenCodeCoreBridge.healMarkdownTail(c.input)
      #expect(swift == c.expected, "\(c.name) swift")
      #expect(rust == c.expected, "\(c.name) rust")
      #expect(rust == swift, "\(c.name) swift/rust parity")
    }
  }

  // MARK: - Markdown Blocks: U+1FEF fence, \[...\] display math, [~] active task items

  @Test func markdownBlockParseParity() throws {
    guard try requireRust() else { return }

    // 1. U+1FEF (GREEK VARIA) fence
    let variaDoc = "Intro\n\u{1FEF}\u{1FEF}\u{1FEF}swift\nlet x = 1\n\u{1FEF}\u{1FEF}\u{1FEF}\nOutro"
    let swiftVaria = OpenCodeMarkdownBlock.blocks(from: variaDoc, inlineCache: nil)
    #expect(swiftVaria.count == 3)
    if case let .code(code) = swiftVaria[1].kind {
      #expect(code.language == "swift")
      #expect(code.source == "let x = 1")
    } else {
      Issue.record("Expected Swift code block for U+1FEF fence")
    }

    let rustVariaJson = try #require(OpenCodeCoreBridge.parseMarkdown(variaDoc))
    let rustVariaArr = try #require(
      JSONSerialization.jsonObject(with: Data(rustVariaJson.utf8)) as? [[String: Any]]
    )
    #expect(rustVariaArr.count == 3)
    let rustCodeBlock = try #require(rustVariaArr[1]["CodeBlock"] as? [String: Any])
    #expect(rustCodeBlock["language"] as? String == "swift")
    #expect(rustCodeBlock["code"] as? String == "let x = 1")
    #expect(rustCodeBlock["closed"] as? Bool == true)

    // 2. \[...\] display math (multi-line and single-line)
    let bracketMathDoc = "\\[\nx^2 + y^2 = z^2\n\\]"
    let swiftMath = OpenCodeMarkdownBlock.blocks(from: bracketMathDoc, inlineCache: nil)
    #expect(swiftMath.count == 1)
    if case let .math(math) = swiftMath[0].kind {
      #expect(math.source == "x^2 + y^2 = z^2")
    } else {
      Issue.record("Expected Swift math block for \\[...\\]")
    }

    let rustMathJson = try #require(OpenCodeCoreBridge.parseMarkdown(bracketMathDoc))
    let rustMathArr = try #require(
      JSONSerialization.jsonObject(with: Data(rustMathJson.utf8)) as? [[String: Any]]
    )
    #expect(rustMathArr.count == 1)
    let rustMathBlock = try #require(rustMathArr[0]["MathBlock"] as? [String: Any])
    #expect(rustMathBlock["tex"] as? String == "x^2 + y^2 = z^2")
    #expect(rustMathBlock["closed"] as? Bool == true)

    let singleLineMath = "\\[ E = mc^2 \\]"
    let rustSingleMathJson = try #require(OpenCodeCoreBridge.parseMarkdown(singleLineMath))
    let rustSingleMathArr = try #require(
      JSONSerialization.jsonObject(with: Data(rustSingleMathJson.utf8)) as? [[String: Any]]
    )
    let rustSingleMathBlock = try #require(rustSingleMathArr.first?["MathBlock"] as? [String: Any])
    #expect(rustSingleMathBlock["tex"] as? String == "E = mc^2")

    // 3. [~] active task items alongside [ ] open and [x] done
    let taskDoc = "- [ ] open\n- [~] active\n- [x] done"
    let swiftTasks = OpenCodeMarkdownBlock.blocks(from: taskDoc, inlineCache: nil)
    #expect(swiftTasks.count == 3)
    let swiftMarkers = swiftTasks.compactMap { block -> String? in
      if case let .listItem(marker, _, _) = block.kind { return marker }
      return nil
    }
    #expect(swiftMarkers == ["[ ]", "[~]", "[x]"])

    let rustTasksJson = try #require(OpenCodeCoreBridge.parseMarkdown(taskDoc))
    let rustTasksArr = try #require(
      JSONSerialization.jsonObject(with: Data(rustTasksJson.utf8)) as? [[String: Any]]
    )
    #expect(rustTasksArr.count == 1)
    let rustList = try #require(rustTasksArr[0]["List"] as? [String: Any])
    #expect(rustList["ordered"] as? Bool == false)
    let rustItems = try #require(rustList["items"] as? [[String: Any]])
    #expect(rustItems.count == 3)
    // Open: checked=false, active omitted
    #expect(rustItems[0]["checked"] as? Bool == false)
    #expect(rustItems[0]["active"] == nil)
    // Active: checked=false, active=true
    #expect(rustItems[1]["checked"] as? Bool == false)
    #expect(rustItems[1]["active"] as? Bool == true)
    // Done: checked=true, active omitted
    #expect(rustItems[2]["checked"] as? Bool == true)
    #expect(rustItems[2]["active"] == nil)
  }

  // MARK: - SyntaxHighlighter: shell echo + generic # comments

  private struct RustHighlightToken: Decodable {
    let start: Int
    let end: Int
    let kind: String
  }

  private struct RustHighlightResult: Decodable {
    let tokens: [RustHighlightToken]
  }

  private func rustTokens(code: String, language: String?) throws -> [(String, String)] {
    let json = try #require(OpenCodeCoreBridge.highlightCode(code, language: language))
    let decoded = try JSONDecoder().decode(RustHighlightResult.self, from: Data(json.utf8))
    let bytes = Array(code.utf8)
    return decoded.tokens.map { tok in
      let slice = String(decoding: bytes[tok.start..<tok.end], as: UTF8.self)
      return (slice, tok.kind)
    }
  }

  private func swiftTokens(code: String, language: String?) -> [(String, String)] {
    let attr = SyntaxHighlighter.highlightNative(code, language: language)
    var out: [(String, String)] = []
    for run in attr.runs {
      guard let color = run.foregroundColor else { continue }
      let kind: String
      if color == ThemePalette.syntaxKeyword { kind = "Keyword" }
      else if color == ThemePalette.syntaxString { kind = "String" }
      else if color == ThemePalette.syntaxNumber { kind = "Number" }
      else if color == ThemePalette.syntaxComment { kind = "Comment" }
      else if color == ThemePalette.syntaxType { kind = "Type" }
      else { continue }
      out.append((String(attr[run.range].characters), kind))
    }
    return out
  }

  @Test func syntaxHighlighterParity() throws {
    guard try requireRust() else { return }

    // 1. Shell `echo` keyword across bash/sh/zsh/shell
    let shellCode = "if [ -n \"$x\" ]; then\n  echo 'hi' # note\nfi"
    for lang in ["bash", "sh", "zsh", "shell"] {
      let rust = try rustTokens(code: shellCode, language: lang)
      let swift = swiftTokens(code: shellCode, language: lang)
      #expect(rust.contains(where: { $0 == ("echo", "Keyword") }), "Rust \(lang) should highlight echo as Keyword")
      #expect(swift.contains(where: { $0 == ("echo", "Keyword") }), "Swift \(lang) should highlight echo as Keyword")
      #expect(rust.map { "\($0.1):\($0.0)" } == swift.map { "\($0.1):\($0.0)" }, "\(lang) full token parity")
    }

    // 2. Explicit unknown code languages still use the generic highlighter.
    let genericCode = "func test() { return 'hi' # note\n}"
    for lang in ["unknown-lang"] as [String?] {
      let rust = try rustTokens(code: genericCode, language: lang)
      let swift = swiftTokens(code: genericCode, language: lang)
      #expect(rust.contains(where: { $0 == ("# note", "Comment") }), "Rust generic should highlight # comment")
      #expect(swift.contains(where: { $0 == ("# note", "Comment") }), "Swift generic should highlight # comment")
      #expect(rust.map { "\($0.1):\($0.0)" } == swift.map { "\($0.1):\($0.0)" }, "generic(\(lang ?? "nil")) full token parity")
      #expect(SyntaxHighlighter.highlight(genericCode, language: lang) == SyntaxHighlighter.highlightNative(genericCode, language: lang), "production parity for \(lang ?? "nil")")
    }

    // Unlabelled and plain-text fences stay uncoloured through ABI 3's canonical
    // plain-fence set; production no longer keeps a separate Swift bypass.
    let plain = SyntaxHighlighter.highlight(genericCode, language: nil)
    #expect(plain == SyntaxHighlighter.highlightNative(genericCode, language: nil))
    #expect(plain.runs.allSatisfy { $0.foregroundColor == nil })
    for lang in [nil, "text", "markdown", "csv"] as [String?] {
      let result = SyntaxHighlighter.highlight(genericCode, language: lang)
      #expect(result == SyntaxHighlighter.highlightNative(genericCode, language: lang), "plain \(lang ?? "nil")")
      #expect(result.runs.allSatisfy { $0.foregroundColor == nil }, "plain \(lang ?? "nil") stays plain")
    }
  }

  // MARK: - ModelSearch: version hyphen-dot, snt/gmn fuzzy, no mid-number digit, tie order

  private func rustRankModelIDs(query: String, catalog: [OpenCodeModel], limit: Int = 20) throws -> [String] {
    let modelsPayload: [[String: Any]] = catalog.map { m in
      [
        "provider_id": m.providerID,
        "model_id": m.modelID,
        "name": m.name,
        "provider_name": ModelProviderGroup.title(for: m.providerID),
      ]
    }
    let reqObj: [String: Any] = [
      "query": query,
      "models": modelsPayload,
      "limit": limit,
    ]
    let reqData = try JSONSerialization.data(withJSONObject: reqObj)
    let reqJson = String(decoding: reqData, as: UTF8.self)
    let outJson = try #require(OpenCodeCoreBridge.rankModels(requestJson: reqJson))
    let pairs = try #require(JSONSerialization.jsonObject(with: Data(outJson.utf8)) as? [[Any]])
    return pairs.compactMap { pair -> String? in
      guard let idx = pair.first as? Int, catalog.indices.contains(idx) else { return nil }
      return catalog[idx].id
    }
  }

  @Test func modelSearchParity() throws {
    guard try requireRust() else { return }

    let sonnet45 = OpenCodeModel(modelID: "claude-sonnet-4-5-20250514", providerID: "anthropic", name: "Claude Sonnet 4.5")
    let opus45 = OpenCodeModel(modelID: "claude-opus-4-5", providerID: "anthropic", name: "Claude Opus 4.5")
    let opus41 = OpenCodeModel(modelID: "claude-opus-4-1", providerID: "anthropic", name: "Claude Opus 4.1")
    let gpt45 = OpenCodeModel(modelID: "gpt-45", providerID: "openai", name: "GPT-45")
    let gpt5 = OpenCodeModel(modelID: "gpt-5", providerID: "openai", name: "GPT-5")
    let gemini25 = OpenCodeModel(modelID: "gemini-2-5-pro", providerID: "google", name: "Gemini 2.5 Pro")
    let gemini4 = OpenCodeModel(modelID: "gemini-4-argon", providerID: "google", name: "Gemini 4 Argon")
    let catalog = [sonnet45, opus45, opus41, gpt45, gpt5, gemini25, gemini4]

    // 1. Version hyphen-dot ("4.5") matches both in exact catalog order
    let versionCatalog = [sonnet45, opus45, opus41, gpt5, gemini25, gemini4]
    let swift45 = ModelSearch.rankNative(versionCatalog, query: "4.5").map(\.id)
    let rust45 = try rustRankModelIDs(query: "4.5", catalog: versionCatalog)
    #expect(swift45 == [sonnet45.id, opus45.id])
    #expect(rust45 == swift45)
    // With gpt-45 present, exact 4.5 matches still rank first in catalog order
    let rust45WithGpt45 = try rustRankModelIDs(query: "4.5", catalog: catalog)
    #expect(Array(rust45WithGpt45.prefix(2)) == [sonnet45.id, opus45.id])

    // 2. 3-char fuzzy subsequence ("snt", "gmn")
    let swiftSnt = ModelSearch.rankNative(catalog, query: "snt").map(\.id)
    let rustSnt = try rustRankModelIDs(query: "snt", catalog: catalog)
    #expect(swiftSnt == [sonnet45.id])
    #expect(rustSnt == swiftSnt)

    let swiftGmn = ModelSearch.rankNative(catalog, query: "gmn").map(\.id)
    let rustGmn = try rustRankModelIDs(query: "gmn", catalog: catalog)
    #expect(swiftGmn == [gemini25.id, gemini4.id])
    #expect(rustGmn == swiftGmn)

    // 3. No mid-number digit match ("14" does not match inside 20250514; "5" does not match inside "45")
    let swift14 = ModelSearch.rankNative(catalog, query: "14").map(\.id)
    let rust14 = try rustRankModelIDs(query: "14", catalog: catalog)
    #expect(swift14.isEmpty)
    #expect(rust14.isEmpty)

    let swift5 = ModelSearch.rankNative(catalog, query: "5").map(\.id)
    let rust5 = try rustRankModelIDs(query: "5", catalog: catalog)
    #expect(!swift5.contains(gpt45.id))
    #expect(!rust5.contains(gpt45.id))
    #expect(rust5.first == gpt5.id)
    #expect(rust5 == swift5)

    // 4. Tie order preserves catalog order both ways
    let pairA = [sonnet45, opus41]
    let pairB = [opus41, sonnet45]
    #expect(try rustRankModelIDs(query: "claude", catalog: pairA) == ModelSearch.rankNative(pairA, query: "claude").map(\.id))
    #expect(try rustRankModelIDs(query: "claude", catalog: pairB) == ModelSearch.rankNative(pairB, query: "claude").map(\.id))
    #expect(try rustRankModelIDs(query: "claude", catalog: pairA) == [sonnet45.id, opus41.id])
    #expect(try rustRankModelIDs(query: "claude", catalog: pairB) == [opus41.id, sonnet45.id])
  }

  // MARK: - Expanded guarded production call sites

  private func diffKindName(_ kind: DiffPreviewLines.Line.Kind) -> String {
    switch kind {
    case .added: "Added"
    case .removed: "Removed"
    case .context: "Context"
    case .hunk: "Hunk"
    }
  }

  @Test func diffPreviewParity() throws {
    guard try requireRust() else { return }

    let patches: [(name: String, patch: String)] = [
      (
        "git_multi_hunk",
        """
        diff --git a/App.swift b/App.swift
        index 1234567..89abcde 100644
        --- a/App.swift
        +++ b/App.swift
        @@ -1,4 +1,5 @@
         context one
        -old line
        +new line
        +extra line
         context two
        @@ -10,2 +11,2 @@ func f()
         keep
        -drop
        +add
        """
      ),
      (
        "standard_index",
        "Index: App.swift\n===\n--- App.swift\n+++ App.swift\n@@ -1 +1 @@\n-a\n+b\n"
      ),
      (
        "trailing_blank_context",
        "@@ -1,2 +1,2 @@\n-old\n+new\n\n"
      ),
      (
        "leading_blank_and_no_final_newline",
        "\n@@ -1 +1 @@\n-old\n+new"
      ),
      (
        "headers_only",
        "--- a/x\n+++ b/x\n\\ No newline at end of file\n"
      ),
    ]

    for entry in patches {
      let native = DiffPreviewLines.linesNative(entry.patch, limit: 60)
      let production = DiffPreviewLines.lines(entry.patch, limit: 60)
      let rust = try #require(OpenCodeCoreBridge.previewDiffLines(entry.patch, limit: 60), "\(entry.name) rust decode")
      #expect(rust.map(\.text) == native.map(\.text), "\(entry.name) text")
      #expect(rust.map(\.kind) == native.map { diffKindName($0.kind) }, "\(entry.name) kinds")
      #expect(production == native, "\(entry.name) production parity")
      for limit in [1, 2, 5] {
        let nativeLimited = DiffPreviewLines.linesNative(entry.patch, limit: limit)
        let rustLimited = try #require(OpenCodeCoreBridge.previewDiffLines(entry.patch, limit: limit), "\(entry.name) limit \(limit)")
        #expect(rustLimited.map(\.text) == nativeLimited.map(\.text), "\(entry.name) limit \(limit) text")
        #expect(DiffPreviewLines.lines(entry.patch, limit: limit) == nativeLimited, "\(entry.name) limit \(limit) production")
      }
    }

    // Legacy spellings where native Preview keeps CR or whitespace-only blank
    // context lines differ from the core; production must stay on native.
    let diverging = [
      "--- a/x\r\n+++ b/x\r\n@@ -1 +1 @@\r\n-old\r\n+new\r\n",
      "@@ -1,2 +1,2 @@\n   \n-old\n+new\n",
    ]
    for patch in diverging {
      #expect(DiffPreviewLines.lines(patch) == DiffPreviewLines.linesNative(patch))
    }
  }

  @Test func retryBackoffProductionParity() throws {
    guard try requireRust() else { return }

    func compare(
      _ policy: RetryPolicy,
      _ steps: [(RetryVerdict, Duration, Bool, Double)],
      label: String
    ) {
      var native = RetryBackoff(policy)
      var bridged = RetryBackoff(policy)
      for (index, step) in steps.enumerated() {
        let nativeDecision = native.decideNative(step.0, elapsed: step.1, offline: step.2, unit: step.3)
        let bridgedDecision = bridged.decide(step.0, elapsed: step.1, offline: step.2, unit: step.3)
        #expect(nativeDecision == bridgedDecision, "\(label) step \(index): native \(nativeDecision) bridged \(bridgedDecision)")
      }
    }

    compare(.request, [
      (.permanent, .zero, false, 0),
      (.transient(retryAfter: nil), .zero, false, 0),
      (.transient(retryAfter: nil), .seconds(1), false, 1),
      (.transient(retryAfter: .seconds(2)), .seconds(3), false, 0.5),
      (.transient(retryAfter: nil), .seconds(7), false, 1),
      (.transient(retryAfter: nil), .seconds(15), false, 0),
      (.transient(retryAfter: nil), .seconds(29), false, 1),
    ], label: "request")

    compare(.send, [
      (.transient(retryAfter: nil), .zero, false, 1),
      (.transient(retryAfter: nil), .seconds(1), false, 0),
      (.transient(retryAfter: nil), .seconds(100), true, 0),
      (.transient(retryAfter: .seconds(120)), .seconds(100), false, 0),
      (.transient(retryAfter: .seconds(2)), .seconds(300), false, 0),
    ], label: "send")

    compare(.stream, [
      (.transient(retryAfter: nil), .zero, false, 1),
      (.transient(retryAfter: nil), .seconds(15), false, 0),
      (.transient(retryAfter: nil), .seconds(16), false, 1),
      (.transient(retryAfter: nil), .seconds(30), false, 0),
      (.transient(retryAfter: nil), .seconds(60), false, 1),
      (.transient(retryAfter: nil), .seconds(20), true, 0),
      (.permanent, .seconds(20), false, 0),
    ], label: "stream")

    compare(.streamOverflow, [
      (.transient(retryAfter: nil), .zero, true, 1),
      (.transient(retryAfter: nil), .seconds(2), false, 0),
    ], label: "streamOverflow")

    compare(.once, [
      (.transient(retryAfter: nil), .zero, false, 1),
      (.transient(retryAfter: nil), .zero, true, 0),
      (.permanent, .zero, false, 0),
    ], label: "once")

    compare(.sessionWait, [
      (.transient(retryAfter: nil), .zero, false, 0.25),
      (.transient(retryAfter: nil), .seconds(3), false, 0.75),
      (.transient(retryAfter: .seconds(4)), .seconds(10), false, 0),
    ], label: "sessionWait")
  }

  @Test func serverPersistenceParity() throws {
    guard try requireRust() else { return }

    let server = OpenCodeServer(
      url: "http://localhost:4096",
      username: "opencode",
      password: "pw",
      alternateURLs: ["https://box.ts.net:4096", "http://100.64.0.3:4096"]
    )
    let expected = ["opencode", "http://100.64.0.3:4096", "http://localhost:4096", "https://box.ts.net:4096"].joined(separator: "|")
    #expect(server.persistenceID == expected)
    let profile = #"{"url":"http://localhost:4096","username":"opencode","alternate_urls":["https://box.ts.net:4096","http://100.64.0.3:4096"]}"#
    #expect(OpenCodeCoreBridge.serverPersistenceID(profileJson: profile) == expected)

    let duplicate = OpenCodeServer(
      url: "http://localhost:4096",
      username: "opencode",
      password: "",
      alternateURLs: ["http://localhost:4096", "http://100.64.0.3:4096"]
    )
    #expect(duplicate.persistenceID == ["opencode", "http://100.64.0.3:4096", "http://localhost:4096"].joined(separator: "|"))

    // Non-canonical legacy spelling keeps the native identifier unchanged.
    let legacy = OpenCodeServer(url: "HTTP://Box.local:80/", username: "opencode", password: "")
    #expect(legacy.persistenceID == "opencode|HTTP://Box.local:80/")
    let emptyUser = OpenCodeServer(url: "http://localhost:4096", username: "", password: "")
    #expect(emptyUser.persistenceID == "|http://localhost:4096")
  }

  private struct MachinePathFixture: Decodable {
    var cases: [Case]
    struct Case: Decodable {
      var text: String
      var machine: String?
      var path: String?
      var url: String?
    }
  }

  @Test func machinePathSharedFixtureParity() throws {
    guard try requireRust() else { return }

    let file = try #require(Bundle(for: MachinePathCasesTests.self).url(forResource: "machine-paths", withExtension: "json"))
    let cases = try JSONDecoder().decode(MachinePathFixture.self, from: Data(contentsOf: file)).cases
    #expect(cases.count == 51)
    for item in cases {
      let rust = OpenCodeCoreBridge.parseMachinePath(item.text)
      let native = MachinePath.parseNative(item.text)
      let production = MachinePath(item.text)
      if let url = item.url {
        let expected = item.machine.flatMap { machine in item.path.map { MachinePath(machine: machine, path: $0) } }
        #expect(native == expected, "native \(item.text)")
        #expect(rust?.machine == item.machine, "rust machine \(item.text)")
        #expect(rust?.path == item.path, "rust path \(item.text)")
        #expect(production == native, "production \(item.text)")
        #expect(production?.query == url, "query \(item.text)")
      } else {
        #expect(native == nil, "native rejects \(item.text)")
        #expect(rust == nil, "rust rejects \(item.text)")
        #expect(production == nil, "production rejects \(item.text)")
      }
    }
    #expect(OpenCodeCoreBridge.parseMachinePath(#"win:C:\Users\x\a.png"#)?.path == #"C:\Users\x\a.png"#)
  }

  @Test func runErrorActionsParity() throws {
    guard try requireRust() else { return }

    let cases: [(type: String, message: String, status: Int?)] = [
      ("aborted", "Aborted", nil),
      ("permission.rejected", "Denied", nil),
      ("provider.invalid-request", "context length exceeded", 400),
      ("provider.invalid-request", "Bad tool schema", 400),
      ("provider.quota", "Usage limit", 429),
      ("provider.free-limit", "Free usage limit", nil),
      ("provider.go-limit", "Go usage limit", nil),
      ("provider.budget-limit", "Budget limit", nil),
      ("provider.model-budget-limit", "Model budget limit", nil),
      ("provider.chatgpt-limit", "ChatGPT limit", nil),
      ("provider.chatgpt-workspace-limit", "ChatGPT workspace limit", nil),
      ("provider.auth", "invalid api key", 401),
      ("provider.no-route", "No route", nil),
      ("provider.unknown", "Unknown model", nil),
      ("provider.unsupported-operation", "Unsupported", nil),
      ("provider.content-filter", "Blocked", nil),
      ("provider.rate-limit", "Too many requests", 429),
      ("provider.internal", "Overloaded", 529),
      ("provider.internal", "Internal server error", 500),
      ("provider.timeout", "Timed out", nil),
      ("provider.transport", "Connection dropped", nil),
      ("provider.invalid-output", "Bad output", nil),
      ("tool.execution", "Tool failed", nil),
      ("something.new", "Borked", nil),
    ]

    for item in cases {
      let error = OpenCodeRunError(type: item.type, message: item.message, status: item.status)
      let native = error.actionsNative.map(\.rawValue)
      let decision = OpenCodeCoreBridge.runErrorDecision(type: item.type, message: item.message, status: item.status)
      #expect(decision?.actions == native, "\(item.type) rust actions")
      #expect(error.actions.map(\.rawValue) == native, "\(item.type) production")
      #expect(error.action?.rawValue == native.first, "\(item.type) primary")
    }

    #expect(OpenCodeRunError(type: "provider.invalid-request", message: "context length", status: 400).actions.map(\.rawValue) == ["compact", "tryAgain", "edit", "switchModel"])
    #expect(OpenCodeRunError(type: "provider.quota", message: "", status: 429).actions.map(\.rawValue) == ["switchModel", "tryAgain", "edit"])
    #expect(OpenCodeRunError(type: "aborted", message: "").actions.isEmpty)
    #expect(OpenCodeRunError(type: "permission.rejected", message: "").actions.isEmpty)

    // Swift's stop rule is exact for legacy non-dotted cancellation types.
    let cancelled = OpenCodeRunError(type: "cancelled", message: "cancelled by user")
    #expect(cancelled.actions == cancelled.actionsNative)
    #expect(!cancelled.actions.isEmpty)
  }

  @Test func modelPickerBridgeContractAndParity() throws {
    guard try requireRust() else { return }

    let requestJson = #"{"query":"argon high","models":[{"modelId":"gemini-4-argon","providerId":"google","name":"Gemini 4 Argon","variants":["low","high"],"catalogId":null,"canonicalProviderId":null,"providerName":null}],"favorites":["google/gemini-4-argon"],"recents":[],"parseLevel":true,"compact":true}"#
    let contract = try #require(OpenCodeCoreBridge.pickModels(requestJson: requestJson))
    #expect(contract.ranked == [0])
    #expect(contract.pick?.modelIndex == 0)
    #expect(contract.pick?.variant == "high")
    #expect(contract.pick?.hasExplicitLevel == true)
    #expect(contract.parsedLevel == "high")
    #expect(contract.parsedTerms == ["argon"])

    let sonnet = OpenCodeModel(modelID: "claude-sonnet-4-5-20250514", providerID: "anthropic", name: "Claude Sonnet 4.5", variants: ["low", "medium", "high"])
    let opus = OpenCodeModel(modelID: "claude-opus-4-5", providerID: "anthropic", name: "Claude Opus 4.5", variants: ["low", "high", "max"])
    let argon = OpenCodeModel(modelID: "gemini-4-argon", providerID: "google", name: "Gemini 4 Argon", catalogID: "gemini-4-argon-cat", variants: ["low", "high"])
    let gpt = OpenCodeModel(modelID: "gpt-5", providerID: "openai", name: "GPT-5", variants: [])
    let workspaceGemini = OpenCodeModel(modelID: "gemini-4", providerID: "console-google", name: "Gemini 4", variants: ["low", "medium", "high"], canonicalProviderID: "google", providerName: "Workspace Google")
    let catalog = [sonnet, opus, argon, gpt, workspaceGemini]

    func assertRank(_ models: [OpenCodeModel], query: String, favorites: Set<String> = [], recents: [String] = [], parseLevel: Bool = false, table: String) {
      let native = ModelSearch.rankNative(models, query: query, favorites: favorites, recents: recents, parseLevel: parseLevel).map(\.id)
      let production = ModelSearch.rank(models, query: query, favorites: favorites, recents: recents, parseLevel: parseLevel).map(\.id)
      #expect(production == native, "\(table) rank \(production) vs \(native)")
    }

    for query in ["", "   ", "4.5", "sonnet 4.5", "anthropic opus", "google", "workspace", "console", "gemini", "gpt", "snt", "gmn", "14", "5", "argon high"] {
      assertRank(catalog, query: query, table: "catalog:\(query)")
      assertRank(catalog, query: query, favorites: [sonnet.id], recents: [opus.id, gpt.id], table: "fav:\(query)")
      assertRank(catalog, query: query, parseLevel: true, table: "level:\(query)")
    }
    assertRank(catalog, query: "claude", favorites: [opus.id], table: "favorite-tie")
    assertRank(catalog, query: "claude", recents: [opus.id], table: "recent-tie")
    assertRank([opus, sonnet], query: "claude", table: "catalog-order")

    func assertPick(_ models: [OpenCodeModel], query: String, favorites: Set<String> = [], recents: [String] = [], table: String) {
      let native = ModelSearch.resolvePickNative(models, query: query, favorites: favorites, recents: recents)
      let production = ModelSearch.resolvePick(models, query: query, favorites: favorites, recents: recents)
      #expect(production?.model.id == native?.model.id, "\(table) model \(String(describing: production?.model.id)) vs \(String(describing: native?.model.id))")
      #expect(production?.variant == native?.variant, "\(table) variant \(String(describing: production?.variant)) vs \(String(describing: native?.variant))")
      #expect(production?.hasExplicitLevel == native?.hasExplicitLevel, "\(table) explicit")
    }

    assertPick(catalog, query: "argon high", table: "argon-high")
    assertPick(catalog, query: "opus max", table: "opus-max")
    assertPick(catalog, query: "opus ultra", table: "opus-ultra")
    assertPick(catalog, query: "sonnet med", table: "sonnet-med")
    assertPick(catalog, query: "sonnet default", table: "sonnet-default")
    assertPick(catalog, query: "gpt", table: "gpt-no-level")
    assertPick(catalog, query: "gemini high", favorites: [workspaceGemini.id], table: "gemini-favorite-high")
    assertPick(catalog, query: "gemini high", recents: [workspaceGemini.id], table: "gemini-recent-high")
    #expect(ModelSearch.resolvePick(catalog, query: "argon high")?.variant == "high")
    #expect(ModelSearch.resolvePick(catalog, query: "sonnet med")?.variant == "medium")
    #expect(ModelSearch.resolvePick(catalog, query: "sonnet default")?.variant == nil)
    #expect(ModelSearch.resolvePick(catalog, query: "sonnet default")?.hasExplicitLevel == true)
  }

  // MARK: - ABI 3: paired copied links/redemption, Mermaid repair, error unwrapping

  @Test func pairingRedemptionAndCopiedLinkParity() throws {
    guard try requireRust() else { return }

    let candidates = [
      "http://localhost:80/",
      "http://LOCALHOST",
      "http://[::1]",
      "https://BOX:443",
      "https://box/",
      "http://box:9000",
    ]
    let local = Array(candidates[0..<3])
    #expect(OpenCodeCoreBridge.redeemOrigins(local) == ["http://localhost:80/", "http://[::1]"])
    #expect(OpenCodeCoreBridge.redeemOrigins(candidates) == ["https://BOX:443", "http://box:9000"])

    let localLink = OpenCodePairingLink(origin: candidates[0], code: "abc", alternateOrigins: Array(candidates[1..<3]))
    #expect(localLink.redeemOrigins == localLink.redeemOriginsNative)
    #expect(localLink.redeemOrigins == ["http://localhost:80/", "http://[::1]"])
    let remoteLink = OpenCodePairingLink(origin: candidates[3], code: "abc", alternateOrigins: Array(candidates[4...]))
    #expect(remoteLink.redeemOrigins == remoteLink.redeemOriginsNative)
    #expect(remoteLink.redeemOrigins == ["https://BOX:443", "http://box:9000"])
    let dualScheme = OpenCodePairingLink(
      origin: "http://box.example.com",
      code: "Dual_1",
      alternateOrigins: ["http://BOX.EXAMPLE.COM:80", "https://box.example.com", "https://box.example.com:443"]
    )
    #expect(dualScheme.redeemOrigins == dualScheme.redeemOriginsNative)
    #expect(dualScheme.redeemOrigins == ["http://box.example.com", "https://box.example.com"])

    let link = "https://abcdefghijklmnop.qrstuvwxyz12.opentunnel.xyz/auth/connect/Ab3_x-9QAb3_x-9QAb3_x-"
    let parsed = try #require(OpenCodeCoreBridge.parsePairingLink(link))
    let wrapped = "\(link.prefix(40))\n  \(link.dropFirst(40))"
    let copied = try #require(OpenCodeCoreBridge.decodeCopied(wrapped))
    #expect(copied.code == parsed.code)
    #expect(copied.urls == parsed.urls)
    let listed = "Links\nhttp://127.0.0.1:4096/auth/connect/\(parsed.code)\n\(link)\n\(link)"
    let merged = try #require(OpenCodeCoreBridge.decodeCopied(listed))
    #expect(merged.urls == ["http://127.0.0.1:4096", parsed.urls[0]])
    #expect(OpenCodeCoreBridge.redeemOrigins(merged.urls) == parsed.urls)
    #expect(OpenCodeCoreBridge.decodeCopied("\(link)/") == nil)
  }

  @Test func mermaidRepairParity() throws {
    guard try requireRust() else { return }

    let sources = [
      "```mermaid\nflowchart TD\n  A --> B\n```",
      "sequenceDiagram\n  participant Opt\n  Opt ->> Host: hello; world\n",
      "flowchart TD\n  A[\u{201C}Kit\u{2019}s Service\u{201D}] --> B",
      "graph LR;\n  A-->B; B-->C",
    ]
    for source in sources {
      let native = MermaidRepair.repairNative(source)
      let rust = try #require(OpenCodeCoreBridge.repairMermaid(source))
      #expect(rust == native, "Rust/native Mermaid repair mismatch for \(source.prefix(24))")
      #expect(MermaidRepair.repair(source) == native, "production Mermaid repair mismatch")
    }
  }

  @Test func unwrapErrorMessageParity() throws {
    guard try requireRust() else { return }

    let body = #"{"error":{"type":"quota","message":"限額","code":"429"}}"#
    for raw in [body, "Error: \(body)", "HTTP 429 \(body) (provider)"] {
      #expect(OpenCodeCoreBridge.unwrapErrorMessage(raw) == "quota: 限額")
    }
    #expect(OpenCodeCoreBridge.unwrapErrorMessage("not JSON") == "not JSON")
    #expect(OpenCodeCoreBridge.unwrapErrorMessage(#"{"error":{"code":"not_ready"},"message":"outer"}"#) == "not_ready")
    // iOS keeps its plain-message line summary; the provider type stays in Details.
    #expect(OpenCodeRunError(type: "custom.failure", message: body).line == "限額")
  }

}
