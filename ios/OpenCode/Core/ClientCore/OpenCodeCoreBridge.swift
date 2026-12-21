import Foundation
#if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
import OpenCodeCore
#endif

/// Optional bridge to the native Rust `opencode_core` XCFramework
/// (`anomalyco/client-core-rs`).
///
/// When `OpenCodeCore` is linked (e.g. via `USE_CLIENT_CORE_RS=1`), `isAvailable`
/// verifies the C ABI version once and exposes typed helpers backed by Rust.
/// When not linked (default builds or app extensions such as `OpenCodeShare`),
/// `isAvailable` is `false` and every method returns `nil` so callers fall back
/// cleanly to Swift implementations.
nonisolated enum OpenCodeCoreBridge: Sendable {
  nonisolated struct ParsedPairingLink: Equatable, Sendable, Decodable {
    let code: String
    let urls: [String]
    let name: String?
  }

  nonisolated struct ParsedOrigin: Equatable, Sendable, Decodable {
    let scheme: String
    let host: String
    let port: UInt16?
    let canonical: String
  }

  nonisolated enum Route: String, Equatable, Sendable, Decodable {
    case loopback = "loopback"
    case tailscale = "tailscale"
    case localNetwork = "local_network"
    case internet = "internet"
  }

  nonisolated struct ParsedMachinePath: Equatable, Sendable, Decodable {
    let machine: String
    let path: String
  }

  nonisolated struct HighlightToken: Equatable, Sendable, Decodable {
    let start: Int
    let end: Int
    let kind: String
  }

  nonisolated struct HighlightResult: Equatable, Sendable, Decodable {
    let tokens: [HighlightToken]
    let truncated_at: Int?
  }

  nonisolated struct DiffLine: Equatable, Sendable, Decodable {
    let kind: String
    let old_line: Int?
    let new_line: Int?
    let text: String
  }

  nonisolated struct RetryDecision: Equatable, Sendable, Decodable {
    let kind: String
    let delay_ms: Int?
    let wait_for_network: Bool?
    let reason: String?
  }

  nonisolated struct RunErrorDecision: Equatable, Sendable, Decodable {
    let category: String
    let actions: [String]
  }

  nonisolated struct ModelPickerPick: Equatable, Sendable, Decodable {
    let modelIndex: Int
    let variant: String?
    let hasExplicitLevel: Bool
  }

  nonisolated struct ModelPickerResult: Equatable, Sendable, Decodable {
    let ranked: [Int]
    let pick: ModelPickerPick?
    let parsedLevel: String?
    let parsedTerms: [String]?
  }

  /// True when the app target is compiled with the optional Rust core enabled.
  /// Parity tests use this to require `isAvailable` instead of silently skipping.
  static var expectsClientCore: Bool {
    #if OPENCODE_CLIENT_CORE_RS
    true
    #else
    false
    #endif
  }

  #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
  private static let abiVerified: Bool = {
    do {
      try OpenCodeCore.verifyABI()
      return true
    } catch {
      fatalError("OpenCodeCore ABI verification failed: \(error)")
    }
  }()
  #endif

  static var isAvailable: Bool {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    abiVerified
    #else
    false
    #endif
  }

  static func parsePairingLink(_ input: String) -> ParsedPairingLink? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.parsePairingLink(input),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(ParsedPairingLink.self, from: data)
    #else
    return nil
    #endif
  }

  static func normalizeOrigin(_ input: String) -> ParsedOrigin? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.normalizeOrigin(input),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(ParsedOrigin.self, from: data)
    #else
    return nil
    #endif
  }

  static func classifyRoute(_ input: String) -> Route? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.classifyRoute(input),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(Route.self, from: data)
    #else
    return nil
    #endif
  }

  static func allowsInsecureHttp(_ url: String) -> Bool? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.allowsInsecureHttp(url)
    #else
    return nil
    #endif
  }

  static func serverPersistenceID(profileJson: String) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.serverPersistenceId(profileJson: profileJson)
    #else
    return nil
    #endif
  }

  /// Rust drives persistence IDs only when the configured addresses are
  /// already canonical; legacy raw spellings keep their native identifier.
  static func serverPersistenceID(url: String, username: String, alternateURLs: [String]) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    var seen: Set<String> = []
    let candidates = ([url] + alternateURLs).filter { seen.insert($0).inserted }
    for candidate in candidates {
      guard let parsed = normalizeOrigin(candidate), parsed.canonical == candidate else { return nil }
    }
    let payload: [String: Any] = [
      "url": url,
      "username": username,
      "alternate_urls": Array(candidates.dropFirst()),
    ]
    guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
    let profileJson = String(decoding: data, as: UTF8.self)
    let native = ([username] + candidates.sorted()).joined(separator: "|")
    guard let rust = try? OpenCodeCore.serverPersistenceId(profileJson: profileJson), rust == native else { return nil }
    return rust
    #else
    return nil
    #endif
  }

  static func evaluateRetry(requestJson: String) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.evaluateRetry(requestJson: requestJson)
    #else
    return nil
    #endif
  }

  static func mergeTranscript(requestJson: String) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.mergeTranscript(requestJson: requestJson)
    #else
    return nil
    #endif
  }

  static func parseMarkdown(_ input: String) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.parseMarkdown(input)
    #else
    return nil
    #endif
  }

  static func healMarkdownTail(_ input: String) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.healMarkdownTail(input)
    #else
    return nil
    #endif
  }

  static func highlightCode(_ code: String, language: String? = nil) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.highlightCode(code, language: language)
    #else
    return nil
    #endif
  }

  static func parseUnifiedDiff(_ patch: String) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.parseUnifiedDiff(patch)
    #else
    return nil
    #endif
  }

  static func diffPreviewLines(_ patch: String, limit: Int) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.diffPreviewLines(patch, limit: limit)
    #else
    return nil
    #endif
  }

  static func rankModels(requestJson: String) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.rankModels(requestJson: requestJson)
    #else
    return nil
    #endif
  }

  static func detectAutocomplete(requestJson: String) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.detectAutocomplete(requestJson: requestJson)
    #else
    return nil
    #endif
  }

  // MARK: - ABI 2 typed helpers

  static func parseMachinePath(_ input: String) -> ParsedMachinePath? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.parseMachinePath(input),
          json != "null",
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(ParsedMachinePath.self, from: data)
    #else
    return nil
    #endif
  }

  static func highlightTokens(_ code: String, language: String?) -> HighlightResult? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.highlightCode(code, language: language),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(HighlightResult.self, from: data)
    #else
    return nil
    #endif
  }

  static func previewDiffLines(_ patch: String, limit: Int) -> [DiffLine]? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.diffPreviewLines(patch, limit: limit),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode([DiffLine].self, from: data)
    #else
    return nil
    #endif
  }

  static func retryDecision(requestJson: String) -> RetryDecision? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.evaluateRetry(requestJson: requestJson),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(RetryDecision.self, from: data)
    #else
    return nil
    #endif
  }

  static func runErrorDecision(type: String, message: String, status: Int?) -> RunErrorDecision? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    var payload: [String: Any] = ["type": type, "message": message]
    if let status { payload["status"] = status }
    guard abiVerified,
          let body = try? JSONSerialization.data(withJSONObject: payload),
          let json = try? OpenCodeCore.classifyRunError(requestJson: String(decoding: body, as: UTF8.self)),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(RunErrorDecision.self, from: data)
    #else
    return nil
    #endif
  }

  static func pickModels(requestJson: String) -> ModelPickerResult? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.pickModels(requestJson: requestJson),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(ModelPickerResult.self, from: data)
    #else
    return nil
    #endif
  }

  // MARK: - ABI 3 helpers

  static func decodeCopied(_ input: String) -> ParsedPairingLink? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified,
          let json = try? OpenCodeCore.decodeCopied(input),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode(ParsedPairingLink.self, from: data)
    #else
    return nil
    #endif
  }

  static func redeemOrigins(_ candidates: [String]) -> [String]? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified,
          let requestData = try? JSONSerialization.data(withJSONObject: candidates),
          let json = try? OpenCodeCore.redeemOrigins(
            requestJson: String(decoding: requestData, as: UTF8.self)
          ),
          let data = json.data(using: .utf8)
    else { return nil }
    return try? JSONDecoder().decode([String].self, from: data)
    #else
    return nil
    #endif
  }

  static func repairMermaid(_ input: String) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.repairMermaid(input)
    #else
    return nil
    #endif
  }

  static func unwrapErrorMessage(_ input: String) -> String? {
    #if OPENCODE_CLIENT_CORE_RS && canImport(OpenCodeCore)
    guard abiVerified else { return nil }
    return try? OpenCodeCore.unwrapErrorMessage(input)
    #else
    return nil
    #endif
  }
}
