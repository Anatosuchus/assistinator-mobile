import SwiftUI

/// A permission in a line or two: its command flattened onto one line, the
/// file it edits, or what it reaches.
struct PermissionSummary: Equatable {
  var text: String
  var isCode: Bool

  init(permission: OpenCodePermissionRequest, command: String?) {
    if let preview = permission.filePreview {
      let lines = preview.patch.split(separator: "\n", omittingEmptySubsequences: false)
      let added = lines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count
      let removed = lines.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count
      text = "\((preview.file as NSString).lastPathComponent)  +\(added) −\(removed)"
      isCode = false
    } else if let command {
      text = Self.flattened(command)
      isCode = true
    } else {
      text = Self.flattened(permission.resources.joined(separator: " "))
      isCode = !permission.resources.isEmpty
    }
  }

  static func flattened(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}

nonisolated enum RequestTunables {
  static let labelHeight = Tunable<CGFloat>("requests.permission.labelHeight", "Action label height", default: 30, in: 20...44, step: 1)
  static let buttonRadius = Tunable<CGFloat>("requests.permission.buttonRadius", "Action corner radius", default: 14, in: 6...24, step: 1)
}

extension View {
  /// A permission action: normal height, its corners the card's family
  /// rather than a capsule.
  /// Applied inside the shared button style, so its size wins.
  func requestPermissionButtonShape() -> some View {
    controlSize(.regular)
      .buttonBorderShape(.roundedRectangle(radius: RequestTunables.buttonRadius.value))
  }
}

/// What a permission would do: the command as a full-width band, or the
/// file and its diff.
struct PermissionPreview: View {
  let permission: OpenCodePermissionRequest
  let command: String?
  let colorScheme: ColorScheme

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let preview = permission.filePreview {
        Text(preview.file)
          .font(TranscriptMetrics.codeFont)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, RequestDockView.edge)
        DiffPreview(patch: preview.patch)
          .padding(.horizontal, RequestDockView.edge)
      } else if let command {
        band(command)
      } else if !permission.resources.isEmpty {
        band(permission.resources.joined(separator: "\n"))
      }
    }
    .padding(.vertical, 4)
  }

  private func band(_ text: String) -> some View {
    Text("\(Text(verbatim: "$ ").foregroundStyle(.tertiary))\(Text(verbatim: text))")
      .font(TranscriptMetrics.codeFont)
      .foregroundStyle(.primary)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, TranscriptBandStyle.verticalPadding)
      .padding(.horizontal, RequestDockView.edge)
      .background(Color.primary.opacity(colorScheme == .dark ? 0.035 : 0.025))
      .overlay(alignment: .top) { HairlineRule() }
      .overlay(alignment: .bottom) { HairlineRule() }
  }
}

/// A unified diff's changed lines, tinted, without the file headers.
private struct DiffPreview: View {
  let patch: String

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(DiffPreviewLines.lines(patch).enumerated()), id: \.offset) { _, line in
        Text(line.text.isEmpty ? " " : line.text)
          .font(TranscriptMetrics.toolFont)
          .foregroundStyle(line.kind.foreground)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 6)
          .background(line.kind.fill)
          .accessibilityLabel(Text(verbatim: line.kind.spoken + String(line.text.dropFirst())))
      }
    }
    .clipShape(.rect(cornerRadius: TranscriptMetrics.controlCornerRadius))
  }
}
