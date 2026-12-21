import SwiftUI

/// The changed lines a permission preview shows for a unified diff, without
/// file headers. Rust drives the normal case; native keeps legacy raw spellings
/// (CRLF or whitespace-only blank lines) and non-Rust builds unchanged.
nonisolated enum DiffPreviewLines {
  struct Line: Equatable {
    enum Kind: Equatable {
      case added, removed, context, hunk
      var foreground: AnyShapeStyle {
        switch self {
        case .added: AnyShapeStyle(ThemePalette.diffAddedText)
        case .removed: AnyShapeStyle(ThemePalette.diffRemovedText)
        case .context: AnyShapeStyle(ThemePalette.text)
        case .hunk: AnyShapeStyle(ThemePalette.secondaryText)
        }
      }
      var fill: Color {
        switch self {
        case .added: ThemePalette.diffAddedFill
        case .removed: ThemePalette.diffRemovedFill
        case .context, .hunk: .clear
        }
      }
      var spoken: String {
        switch self {
        case .added: "Added: "
        case .removed: "Removed: "
        case .context, .hunk: ""
        }
      }
    }
    var kind: Kind
    var text: String
  }

  static func lines(_ patch: String, limit: Int = 60) -> [Line] {
    if limit > 0, !patch.utf8.contains(0x0D), !hasWhitespaceOnlyBlankLine(patch),
       let coreLines = OpenCodeCoreBridge.previewDiffLines(patch, limit: limit) {
      let converted = coreLines.compactMap { line -> Line? in
        let kind: Line.Kind
        switch line.kind {
        case "Added": kind = .added
        case "Removed": kind = .removed
        case "Context": kind = .context
        case "Hunk": kind = .hunk
        default: return nil
        }
        return Line(kind: kind, text: line.text)
      }
      if converted.count == coreLines.count { return converted }
    }
    return linesNative(patch, limit: limit)
  }

  /// Native reference kept as the fallback and the differential parity oracle.
  static func linesNative(_ patch: String, limit: Int = 60) -> [Line] {
    var result: [Line] = []
    for raw in patch.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(raw)
      if line.hasPrefix("Index:") || line.hasPrefix("===") || line.hasPrefix("---") || line.hasPrefix("+++") || line.hasPrefix("\\") { continue }
      let kind: Line.Kind = line.hasPrefix("@@") ? .hunk : line.hasPrefix("+") ? .added : line.hasPrefix("-") ? .removed : .context
      if kind == .context, line.isEmpty, result.isEmpty { continue }
      result.append(Line(kind: kind, text: line))
      if result.count == limit { break }
    }
    while result.last?.kind == .context && result.last?.text.isEmpty == true { result.removeLast() }
    return result
  }

  private static func hasWhitespaceOnlyBlankLine(_ patch: String) -> Bool {
    patch.split(separator: "\n", omittingEmptySubsequences: false).contains { line in
      !line.isEmpty && line.allSatisfy(\.isWhitespace)
    }
  }
}
