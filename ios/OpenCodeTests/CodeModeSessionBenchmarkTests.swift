import ComposableArchitecture
import Darwin
import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import OpenCode

/// Benchmark and regression coverage for a Code Mode-heavy subagent session
/// shaped like a real live session (402 messages, 390 `execute` calls,
/// 586 reported tool calls, ~6 MB of JSON history). The fixture is synthetic:
/// every string is deterministic filler sized from the sanitized structural
/// shape in `ios/perf/fixtures/codemode-session-shape.json`.
///
/// Run the benchmark with `TEST_RUNNER_CODEMODE_PERF_BENCH=1`.
nonisolated final class CodeModeSessionBenchmarkTests: XCTestCase {
  // MARK: - Fixture

  struct SyntheticFixture {
    var initial30: Data
    var historyPages: [Data]
    var allMessages: [[String: Any]]
    var initialCount: Int
    var historyMessageCount: Int
  }

  static func shapeURL() throws -> URL {
    let root = try resolveRepoRoot(filePath: #filePath)
    return root.appendingPathComponent("perf/fixtures/codemode-session-shape.json")
  }

  static func loadShape() throws -> [String: Any] {
    let data = try Data(contentsOf: shapeURL())
    let object = try JSONSerialization.jsonObject(with: data)
    return try XCTUnwrap(object as? [String: Any])
  }

  static func filler(bytes: Int, seed: Int, lineEvery: Int = 0) -> String {
    guard bytes > 0 else { return "" }
    var result = ""
    result.reserveCapacity(bytes + bytes / 64 + 1)
    let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789 ")
    var state = UInt64(truncatingIfNeeded: seed &* 2_654_435_761 &+ 1)
    var column = 0
    var remaining = bytes
    while remaining > 0 {
      if lineEvery > 0, column >= lineEvery {
        result.append("\n")
        column = 0
        remaining -= 1
        continue
      }
      state = state &* 6364136223846793005 &+ 1442695040888963407
      result.append(alphabet[Int((state >> 33) % UInt64(alphabet.count))])
      column += 1
      remaining -= 1
    }
    return result
  }

  static func makeMessage(shape: [String: Any], index: Int, baseTime: Double) throws -> [String: Any] {
    let type = try XCTUnwrap(shape["type"] as? String)
    let id = String(format: "msg_bench_%023d", index)
    let created = baseTime + Double(index) * 1000
    switch type {
    case "assistant":
      let parts = try XCTUnwrap(shape["parts"] as? [[String: Any]])
      var content: [[String: Any]] = []
      var partIndex = 0
      for part in parts {
        let partType = try XCTUnwrap(part["type"] as? String)
        switch partType {
        case "reasoning":
          let length = try XCTUnwrap(part["len"] as? Int)
          content.append([
            "native": ["reasoningField": "reasoning_content"],
            "text": filler(bytes: length, seed: index * 17 + partIndex, lineEvery: 30),
            "time": ["created": created + 1, "completed": created + 2],
            "type": "reasoning",
          ])
        case "text":
          let length = try XCTUnwrap(part["len"] as? Int)
          content.append([
            "id": "prt_bench_text_\(index)",
            "text": filler(bytes: length, seed: index * 17 + partIndex, lineEvery: 0),
            "time": ["created": created + 1, "completed": created + 2],
            "type": "text",
          ])
        case "tool":
          let codeLength = try XCTUnwrap(part["code_len"] as? Int)
          let inputKeys = (part["input_keys"] as? [String]) ?? ["code"]
          var input: [String: Any] = ["code": filler(bytes: codeLength, seed: index * 31 + partIndex, lineEvery: 50)]
          if inputKeys.contains("timeout") { input["timeout"] = 120_000 }
          if inputKeys.contains("background") { input["background"] = true }
          let outputLength = (part["output_len"] as? Int) ?? 0
          let chunks = max(1, (part["output_chunks"] as? Int) ?? 1)
          var outputContent: [[String: Any]] = []
          if outputLength > 0 {
            let base = outputLength / chunks
            for chunk in 0..<chunks {
              let length = chunk == chunks - 1 ? outputLength - base * (chunks - 1) : base
              outputContent.append([
                "type": "text",
                "text": filler(bytes: length, seed: index * 53 + partIndex + chunk, lineEvery: 60),
              ])
            }
          }
          var state: [String: Any] = [
            "status": (part["status"] as? String) ?? "completed",
            "input": input,
            "metadata": [:],
          ]
          if !outputContent.isEmpty { state["content"] = outputContent }
          let metadataKeys = (part["metadata_keys"] as? [String]) ?? []
          var metadata: [String: Any] = [:]
          let calls = (part["calls"] as? [[String: Any]]) ?? []
          if metadataKeys.contains("toolCalls") {
            var callObjects: [[String: Any]] = []
            for (callIndex, call) in calls.enumerated() {
              let tool = (call["tool"] as? String) ?? "shell"
              let status = (call["status"] as? String) ?? "completed"
              let inputLengths = (call["inputs"] as? [String: Int]) ?? [:]
              let keys = (call["ikeys"] as? [String]) ?? []
              var callInput: [String: Any] = [:]
              for (keyIndex, key) in keys.enumerated() {
                if key == "timeout" { callInput[key] = 120_000 }
                else if key == "limit" { callInput[key] = 50 }
                else if key == "offset" { callInput[key] = 0 }
                else {
                  let length = inputLengths[key] ?? 16
                  let lineEvery: Int = (key == "command" || key == "prompt" || key == "content") ? 48 : 0
                  callInput[key] = filler(bytes: length, seed: index * 97 + partIndex * 7 + callIndex * 13 + keyIndex, lineEvery: lineEvery)
                }
              }
              callObjects.append(["tool": tool, "status": status, "input": callInput])
            }
            metadata["toolCalls"] = callObjects
          }
          if metadataKeys.contains("truncated") { metadata["truncated"] = (part["truncated"] as? Bool) ?? false }
          if metadataKeys.contains("error"), (part["error"] as? Bool) == true { metadata["error"] = true }
          if metadataKeys.contains("background") { metadata["background"] = true }
          if metadataKeys.contains("outputPath") { metadata["outputPath"] = filler(bytes: 64, seed: index + 7, lineEvery: 0) }
          if metadataKeys.contains("jobID") { metadata["jobID"] = filler(bytes: 24, seed: index + 9, lineEvery: 0) }
          if metadataKeys.contains("files"), let filesLength = part["files_len"] as? Int {
            let count = max(1, (part["files_count"] as? Int) ?? 1)
            let perFile = max(120, filesLength / count)
            var files: [[String: Any]] = []
            for fileIndex in 0..<count {
              let patchLength = max(0, perFile - 160)
              files.append([
                "additions": 12,
                "deletions": 3,
                "file": filler(bytes: 35, seed: index * 11 + fileIndex, lineEvery: 0),
                "patch": filler(bytes: patchLength, seed: index * 19 + fileIndex, lineEvery: 56),
                "status": "modified",
              ])
            }
            metadata["files"] = files
          }
          state["metadata"] = metadata
          var time: [String: Any] = ["created": created + 3, "ran": created + 4]
          if (part["status"] as? String) == "completed" { time["completed"] = created + 5 }
          content.append([
            "executed": true,
            "id": String(format: "prt_bench_tool_%019d", index * 4 + partIndex),
            "name": (part["name"] as? String) ?? "execute",
            "state": state,
            "type": "tool",
            "time": time,
          ])
        default:
          break
        }
        partIndex += 1
      }
      return [
        "agent": "general",
        "content": content,
        "cost": 0.0123,
        "finish": "stop",
        "id": id,
        "model": ["id": "deepseek-v4.1-flash", "providerID": "opencode", "variant": "max"],
        "rawFinish": "stop",
        "time": ["completed": created + 10, "created": created, "firstToken": created + 2, "streamed": created + 9],
        "tokens": ["cache": ["read": 1000, "write": 0], "input": 100, "output": 50, "reasoning": 40],
        "type": "assistant",
      ]
    case "user":
      let length = (shape["text_len"] as? Int) ?? 0
      var message: [String: Any] = [
        "id": id,
        "text": filler(bytes: length, seed: index, lineEvery: 0),
        "time": ["created": created],
        "type": "user",
      ]
      if index == 0 {
        message["metadata"] = ["notification": ["callbackURL": filler(bytes: 305, seed: 42, lineEvery: 0)]]
      }
      return message
    case "synthetic":
      let length = (shape["text_len"] as? Int) ?? 0
      var metadata: [String: Any] = [:]
      if let source = shape["source"] as? String { metadata["source"] = source }
      if let state = shape["state"] as? String { metadata["state"] = state }
      if metadata["source"] as? String == "shell" { metadata["jobID"] = filler(bytes: 24, seed: index, lineEvery: 0) }
      return [
        "description": filler(bytes: 120, seed: index + 3, lineEvery: 0),
        "id": id,
        "metadata": metadata,
        "text": filler(bytes: length, seed: index + 5, lineEvery: 0),
        "time": ["created": created],
        "type": "synthetic",
      ]
    case "system":
      let length = (shape["text_len"] as? Int) ?? 0
      return [
        "description": filler(bytes: 180, seed: index + 11, lineEvery: 0),
        "id": id,
        "metadata": ["notice": true],
        "text": filler(bytes: length, seed: index + 13, lineEvery: 0),
        "time": ["created": created],
        "type": "system",
      ]
    case "compaction":
      let length = (shape["summary_len"] as? Int) ?? 0
      return [
        "id": id,
        "model": ["id": "deepseek-v4.1-flash", "providerID": "opencode", "variant": "max"],
        "status": "completed",
        "summary": filler(bytes: length, seed: index + 17, lineEvery: 120),
        "time": ["created": created, "completed": created + 10],
        "tokens": ["cache": ["read": 1000, "write": 0], "input": 100, "output": 50, "reasoning": 40],
        "type": "compaction",
      ]
    default:
      throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unknown type \(type)"])
    }
  }

  static func encodePage(_ messages: [[String: Any]], nextCursor: String?) throws -> Data {
    var payload: [String: Any] = ["data": messages]
    if let nextCursor {
      payload["cursor"] = ["next": nextCursor, "previous": "cursor-prev-\(nextCursor.count)"]
    }
    return try JSONSerialization.data(withJSONObject: payload)
  }

  static func makeFixture(limit: Int = 30) throws -> SyntheticFixture {
    let shape = try loadShape()
    let shapes = try XCTUnwrap(shape["messages_shape"] as? [[String: Any]])
    let baseTime = 1_797_300_000_000.0
    var messages: [[String: Any]] = []
    messages.reserveCapacity(shapes.count)
    for (index, item) in shapes.enumerated() {
      messages.append(try makeMessage(shape: item, index: index, baseTime: baseTime))
    }
    let count = messages.count
    let initialMessages = Array(messages[(count - limit)...].reversed())
    let initial = try encodePage(initialMessages, nextCursor: "cursor-1")
    var pages: [Data] = []
    var olderEnd = count - limit
    var pageNumber = 2
    while olderEnd > 0 {
      let olderStart = max(0, olderEnd - 80)
      let chunk = Array(messages[olderStart..<olderEnd].reversed())
      pages.append(try encodePage(chunk, nextCursor: olderStart > 0 ? "cursor-\(pageNumber)" : nil))
      olderEnd = olderStart
      pageNumber += 1
    }
    return SyntheticFixture(
      initial30: initial,
      historyPages: pages,
      allMessages: messages,
      initialCount: limit,
      historyMessageCount: count
    )
  }

  // MARK: - Timing helpers

  static func physicalFootprintKB() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
      }
    }
    guard result == KERN_SUCCESS else { return 0 }
    return UInt64(info.phys_footprint) / 1024
  }

  static func measure<T>(_ name: String, runs: Int = 7, warmup: Int = 1, body: () throws -> T) rethrows {
    var checksum = 0
    for _ in 0..<warmup {
      let value = try body()
      checksum &+= "\(value)".hashValue
    }
    var samples: [Double] = []
    samples.reserveCapacity(runs)
    for _ in 0..<runs {
      let start = DispatchTime.now().uptimeNanoseconds
      let value = try body()
      let end = DispatchTime.now().uptimeNanoseconds
      checksum &+= "\(value)".hashValue
      samples.append(Double(end - start) / 1_000_000)
    }
    let sorted = samples.sorted()
    let median = sorted[sorted.count / 2]
    let minV = sorted.first ?? 0
    let maxV = sorted.last ?? 0
    let deviations = sorted.map { abs($0 - median) }.sorted()
    let mad = deviations[deviations.count / 2]
    print(String(format: "METRIC %@=%.3f mad=%.3f min=%.3f max=%.3f checksum=%d", name, median, mad, minV, maxV, checksum))
  }

  static func decodeItems(_ data: Data) throws -> [OpenCodeTranscriptItem] {
    try OpenCodeClient.decodeTranscriptPage(data).items
  }

  /// Fresh copies whose script-call caches are empty, for a cold grouping read.
  static func resettingScriptCalls(_ items: [OpenCodeTranscriptItem]) -> [OpenCodeTranscriptItem] {
    items.map { item in
      guard case let .tool(id, call) = item else { return item }
      var fresh = call
      fresh.metadata["__bench_reset"] = .bool(true)
      fresh.metadata["__bench_reset"] = nil
      return .tool(id: id, call: fresh)
    }
  }

  /// Structural sanity test: runs with the normal unit suite.
  func testSyntheticFixtureMatchesMeasuredShape() throws {
    let fixture = try Self.makeFixture()
    let initialBytes = fixture.initial30.count
    let totalBytes = initialBytes + fixture.historyPages.reduce(0) { $0 + $1.count }
    let initialItems = try Self.decodeItems(fixture.initial30)
    var pageItems: [[OpenCodeTranscriptItem]] = []
    for page in fixture.historyPages {
      pageItems.append(try Self.decodeItems(page))
    }
    let items = pageItems.reversed().flatMap { $0 } + initialItems
    let execCount = items.reduce(0) { sum, item in
      if case let .tool(_, call) = item, call.name == "execute" { return sum + 1 }
      return sum
    }
    let entries = TranscriptEntry.build(from: items)
    let toolGroups = entries.compactMap { entry -> [OpenCodeTranscriptItem]? in
      if case let .toolGroup(_, tools) = entry { return tools }
      return nil
    }
    let shape = try Self.loadShape()
    let shapes = try XCTUnwrap(shape["messages_shape"] as? [[String: Any]])
    let rawCalls = shapes.reduce(0) { sum, message in
      sum + ((message["parts"] as? [[String: Any]]) ?? []).reduce(0) { $0 + ((($1["calls"] as? [[String: Any]]) ?? []).count) }
    }
    XCTAssertEqual(fixture.historyMessageCount, 402, "The live session had 402 messages in the captured shape")
    XCTAssertEqual(items.count, 401, "Two system messages parse to no transcript item")
    XCTAssertEqual(execCount, 390, "390 Code Mode execute calls")
    XCTAssertEqual(rawCalls, 586, "586 reported tool calls in the shape")
    XCTAssertEqual(entries.count, 9, "Four tool groups, compaction, two prompts, the text reply and its reply end")
    XCTAssertEqual(toolGroups.map(\.count), [44, 211, 122, 20])
    let biggest = try XCTUnwrap(toolGroups.max(by: { $0.count < $1.count }))
    XCTAssertEqual(InlineToolRow.rows(biggest).count, 238, "The 211-tool group renders 238 script rows")
    XCTAssertTrue((5_600_000...6_500_000).contains(totalBytes), "Synthetic history bytes \(totalBytes)")
    XCTAssertTrue((350_000...470_000).contains(initialBytes), "Synthetic initial window bytes \(initialBytes)")
  }

  /// Show More must actually grow the hosted Used N band, not just mutate
  /// state: this drives the real SwiftUI observation path.
  @MainActor
  func testShowMoreResizesHostedUsedNBand() throws {
    let fixture = try Self.makeFixture()
    let initial = try Self.decodeItems(fixture.initial30)
    var pageItems: [[OpenCodeTranscriptItem]] = []
    for page in fixture.historyPages {
      pageItems.append(try Self.decodeItems(page))
    }
    let items = pageItems.reversed().flatMap { $0 } + initial
    let entries = TranscriptEntry.build(from: items)
    let biggest = try XCTUnwrap(entries.compactMap { entry -> [OpenCodeTranscriptItem]? in
      if case let .toolGroup(_, tools) = entry { return tools }
      return nil
    }.max(by: { $0.count < $1.count }))
    let entry = TranscriptEntry.toolGroup(id: biggest[0].id, tools: biggest)
    let totalRows = InlineToolRow.rows(biggest).count
    XCTAssertEqual(totalRows, 238)
    XCTAssertEqual(TranscriptDisclosureState.toolGroupInitialRows, 32)

    let disclosure = TranscriptDisclosureState()
    disclosure.toolGroups.insert(entry.id)
    let host = Self.makeEntryHost(entry: entry, disclosure: disclosure)
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 393, height: 800)
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }
    let proposal = CGSize(width: 393, height: CGFloat.greatestFiniteMagnitude)
    host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 800)
    func measuredHeight() -> CGFloat {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
      let height = host.sizeThatFits(in: proposal).height
      host.view.frame = CGRect(x: 0, y: 0, width: 393, height: min(height, 800))
      host.view.layoutIfNeeded()
      return height
    }
    let before = measuredHeight()
    disclosure.showMoreToolGroupRows(entry.id, total: totalRows)
    let after = measuredHeight()
    XCTAssertGreaterThan(after, before, "Show More must grow the hosted band (before \(before) after \(after))")
    XCTAssertEqual(disclosure.toolGroupRowLimit(entry.id, total: totalRows), 96)
  }

  // MARK: - Benchmarks

  @MainActor
  func testCodeModeSessionBenchmarks() async throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["CODEMODE_PERF_BENCH"] == "1",
      "Set TEST_RUNNER_CODEMODE_PERF_BENCH=1 to run the Code Mode session benchmark"
    )
    let fixture = try Self.makeFixture()
    print("METRIC fixture_initial30_bytes=\(fixture.initial30.count)")
    print("METRIC fixture_history_pages_bytes=\(fixture.historyPages.map(\.count))")
    print("METRIC fixture_total_bytes=\(fixture.initial30.count + fixture.historyPages.reduce(0) { $0 + $1.count })")

    // 1. Cold decode + mapping of the initial 30-message window.
    var initialItems: [OpenCodeTranscriptItem] = []
    let footprintBefore = Self.physicalFootprintKB()
    try Self.measure("decode_initial30_ms") {
      OpenCodeClient.clearParsedMessages()
      let items = try Self.decodeItems(fixture.initial30)
      initialItems = items
      return items.count
    }
    print("METRIC decode_initial30_footprint_delta_kb=\(Int(Self.physicalFootprintKB()) - Int(footprintBefore))")

    try Self.measure("decode_initial30_json_only_ms") {
      OpenCodeClient.clearParsedMessages()
      let payload = try JSONDecoder().decode(OpenCodeClient.MessagesPayload.self, from: fixture.initial30)
      return payload.data.count
    }
    let predecodedInitial = try JSONDecoder().decode(OpenCodeClient.MessagesPayload.self, from: fixture.initial30)
    Self.measure("decode_initial30_map_only_ms") {
      OpenCodeClient.clearParsedMessages()
      var count = 0
      for message in predecodedInitial.data { count += OpenCodeClient.parsedItems(for: message).count }
      return count
    }

    // 2. Full-history load: decode + map every history page, group.
    var allHistoryPagesItems: [[OpenCodeTranscriptItem]] = []
    try Self.measure("decode_history_pages_ms") {
      OpenCodeClient.clearParsedMessages()
      var items: [[OpenCodeTranscriptItem]] = []
      for page in fixture.historyPages {
        items.append(try Self.decodeItems(page))
      }
      allHistoryPagesItems = items
      return items.reduce(0) { $0 + $1.count }
    }
    // decodeTranscriptPage returns oldest-first within each page. History pages
    // are newest-first; initial30 is the newest window.
    let initialChronological = initialItems
    let olderChronological = allHistoryPagesItems.reversed().flatMap { $0 }
    let allItems = olderChronological + initialChronological
    print("METRIC fixture_items=\(allItems.count)")
    Self.measure("transcript_build_full_ms") {
      TranscriptEntry.build(from: allItems).count
    }
    Self.measure("transcript_build_initial30_ms") {
      TranscriptEntry.build(from: initialChronological).count
    }
    Self.measure("merge_transcript_initial30_ms") {
      SessionFeature.mergeTranscript(fetched: initialChronological, into: []).count
    }
    let newestHistoryPage = try Self.decodeItems(fixture.historyPages[0])
    Self.measure("merge_history_page_ms") {
      let merged = SessionFeature.mergeTranscript(fetched: newestHistoryPage, into: initialChronological)
      return merged.count
    }
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let locale = Locale(identifier: "en_US")
    var calNow = Date(timeIntervalSinceReferenceDate: 0)
    Self.measure("projection_initial30_ms") {
      let cache = SessionTranscriptView.ProjectionCache()
      let visible = cache.resolveVisibleItems(
        items: initialChronological, revision: 1, visibleLimit: 30,
        browsingWindowStartID: nil, revertMessageID: nil, compute: { initialChronological }
      )
      let (entries, _) = cache.resolveEntries(
        visibleItems: visible, allItems: initialChronological, revision: 1,
        showsWorking: false, failedFinale: false, models: [], sentNow: nil, mark: nil,
        now: calNow, calendar: cal, locale: locale
      )
      return entries.count
    }
    Self.measure("projection_full_ms") {
      let cache = SessionTranscriptView.ProjectionCache()
      let visible = cache.resolveVisibleItems(
        items: allItems, revision: 2, visibleLimit: 45,
        browsingWindowStartID: nil, revertMessageID: nil, compute: { Array(allItems.suffix(45)) }
      )
      let (entries, _) = cache.resolveEntries(
        visibleItems: visible, allItems: allItems, revision: 2,
        showsWorking: false, failedFinale: false, models: [], sentNow: nil, mark: nil,
        now: calNow, calendar: cal, locale: locale
      )
      return entries.count
    }
    let fullEntries = TranscriptEntry.build(from: allItems)
    let groups = fullEntries.compactMap { entry -> [OpenCodeTranscriptItem]? in
      if case let .toolGroup(_, tools) = entry { return tools }
      return nil
    }
    let initialEntries = TranscriptEntry.build(from: initialChronological)
    let initialGroups = initialEntries.compactMap { entry -> [OpenCodeTranscriptItem]? in
      if case let .toolGroup(_, tools) = entry { return tools }
      return nil
    }
    print("METRIC fixture_groups=\(groups.map(\.count)) initial_groups=\(initialGroups.map(\.count))")

    // 3. Pure Code Mode row grouping/parsing costs.
    let smallGroup = initialGroups.max(by: { $0.count < $1.count }) ?? initialChronological
    let bigGroup = groups.max(by: { $0.count < $1.count }) ?? allItems
    Self.measure("inline_rows_small_group_ms") {
      InlineToolRow.rows(smallGroup).count
    }
    Self.measure("inline_rows_big_group_ms") {
      InlineToolRow.rows(bigGroup).count
    }
    Self.measure("inline_rows_big_group_cold_ms") {
      InlineToolRow.rows(Self.resettingScriptCalls(bigGroup)).count
    }
    Self.measure("inline_rows_big_group_x10_ms") {
      var count = 0
      for _ in 0..<10 { count += InlineToolRow.rows(bigGroup).count }
      return count
    }
    Self.measure("inline_header_big_group_ms") {
      InlineToolGroupHeader(bigGroup).failed
    }
    Self.measure("inline_rows_all_groups_ms") {
      groups.reduce(0) { $0 + InlineToolRow.rows($1).count }
    }
    print("METRIC fixture_big_group_rows=\(InlineToolRow.rows(bigGroup).count) small_group_rows=\(InlineToolRow.rows(smallGroup).count)")

    // 4. SwiftUI hosted layout costs (collapsed vs expanded; single row toggle).
    try await Self.runLayoutBenchmarks(
      smallGroup: smallGroup,
      bigGroup: bigGroup,
      initialEntries: initialEntries,
      fullEntries: fullEntries
    )

    // 5. Real transcript list controller: collapsed open, expand giant group,
    // single-row disclosure, and collapse.
    try await Self.runListBenchmarks(
      initialItems: initialChronological,
      allItems: allItems
    )
    fflush(stdout)
  }

  @MainActor
  private static func server() -> OpenCodeServer {
    OpenCodeServer(url: "http://127.0.0.1:4096", username: "opencode", password: "")
  }

  @MainActor
  private static func makeEntryHost(
    entry: TranscriptEntry,
    disclosure: TranscriptDisclosureState,
    rowID: String? = nil
  ) -> UIHostingController<TranscriptEntryView> {
    let server = server()
    let view = TranscriptEntryView(
      entry: entry,
      rowID: rowID,
      server: server,
      sessionID: "ses_bench",
      directory: "/work/app",
      onPreviewImage: { _ in },
      disclosure: disclosure,
      send: { _ in }
    )
    return UIHostingController(rootView: view)
  }

  @MainActor
  private static func measureViewHeight(
    entry: TranscriptEntry,
    disclosure: TranscriptDisclosureState,
    rowID: String? = nil
  ) -> CGFloat {
    let host = makeEntryHost(entry: entry, disclosure: disclosure, rowID: rowID)
    let size = host.sizeThatFits(in: CGSize(width: 393, height: CGFloat.greatestFiniteMagnitude))
    return size.height
  }

  @MainActor
  private static func runLayoutBenchmarks(
    smallGroup: [OpenCodeTranscriptItem],
    bigGroup: [OpenCodeTranscriptItem],
    initialEntries: [TranscriptEntry],
    fullEntries: [TranscriptEntry]
  ) async throws {
    let smallEntry = TranscriptEntry.toolGroup(id: smallGroup[0].id, tools: smallGroup)
    let bigEntry = TranscriptEntry.toolGroup(id: bigGroup[0].id, tools: bigGroup)
    print("METRIC layout_small_tools=\(smallGroup.count) layout_big_tools=\(bigGroup.count)")

    // Collapsed group header: 20 tools and 211 tools.
    measure("layout_collapsed_group20_ms") {
      let disclosure = TranscriptDisclosureState()
      return measureViewHeight(entry: smallEntry, disclosure: disclosure)
    }
    measure("layout_collapsed_group211_ms") {
      let disclosure = TranscriptDisclosureState()
      return measureViewHeight(entry: bigEntry, disclosure: disclosure)
    }

    // Expanded bands (all script rows at once inside one hosted cell).
    measure("layout_expanded_group20_ms", runs: 3) {
      let disclosure = TranscriptDisclosureState()
      disclosure.toolGroups.insert(smallEntry.id)
      return measureViewHeight(entry: smallEntry, disclosure: disclosure)
    }
    measure("layout_expanded_group211_ms", runs: 3) {
      let disclosure = TranscriptDisclosureState()
      disclosure.toolGroups.insert(bigEntry.id)
      return measureViewHeight(entry: bigEntry, disclosure: disclosure)
    }

    measure("layout_expanded_group211_page2_ms", runs: 3) {
      let disclosure = TranscriptDisclosureState()
      disclosure.toolGroups.insert(bigEntry.id)
      disclosure.showMoreToolGroupRows(bigEntry.id, total: InlineToolRow.rows(bigGroup).count)
      return measureViewHeight(entry: bigEntry, disclosure: disclosure)
    }

    // Single Code Mode row toggle in the expanded giant group.
    try await MainActor.run {
      let disclosure = TranscriptDisclosureState()
      disclosure.toolGroups.insert(bigEntry.id)
      let host = makeEntryHost(entry: bigEntry, disclosure: disclosure)
      let size = CGSize(width: 393, height: CGFloat.greatestFiniteMagnitude)
      let collapsedHeight = host.sizeThatFits(in: size).height
      let rows = InlineToolRow.rows(bigGroup)
      guard let row = rows.first(where: { $0.kind.isScript }) ?? rows.first else { return }
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
      let window = scene.map { UIWindow(windowScene: $0) }
      window?.frame = CGRect(x: 0, y: 0, width: 393, height: 800)
      window?.rootViewController = host
      window?.makeKeyAndVisible()
      host.view.frame = CGRect(x: 0, y: 0, width: 393, height: collapsedHeight)
      host.view.layoutIfNeeded()
      func settle() {
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let updated = host.sizeThatFits(in: size)
        host.view.frame.size.height = updated.height
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        host.view.layoutIfNeeded()
      }
      settle()
      var openSamples: [Double] = []
      var closeSamples: [Double] = []
      for _ in 0..<5 {
        disclosure.toggle(\.tools, row.id, in: bigEntry.id, playHaptic: false, trackMotion: false)
        let start = DispatchTime.now().uptimeNanoseconds
        settle()
        openSamples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        disclosure.toggle(\.tools, row.id, in: bigEntry.id, playHaptic: false, trackMotion: false)
        let start2 = DispatchTime.now().uptimeNanoseconds
        settle()
        closeSamples.append(Double(DispatchTime.now().uptimeNanoseconds - start2) / 1_000_000)
      }
      window?.isHidden = true
      func report(_ name: String, _ samples: [Double]) {
        let sorted = samples.sorted()
        print(String(format: "METRIC %@=%.3f min=%.3f max=%.3f", name, sorted[sorted.count / 2], sorted.first ?? 0, sorted.last ?? 0))
      }
      report("layout_toggle_row_open_ms", openSamples)
      report("layout_toggle_row_close_ms", closeSamples)
    }
  }

  @MainActor
  private static func makeListHarness(
    items: [OpenCodeTranscriptItem]
  ) throws -> (
    controller: TranscriptListViewController,
    configuration: TranscriptListViewController.Configuration,
    list: UICollectionView,
    window: UIWindow
  ) {
    let server = server()
    let session = OpenCodeSession(id: "ses_bench", title: "Bench", projectID: "p", directory: "/work/app", updatedAt: .distantPast)
    let store = Store(initialState: SessionFeature.State(server: server, session: session, cachedItems: items)) {
      Reduce<SessionFeature.State, SessionFeature.Action> { _, _ in .none }
    }
    let configuration = TranscriptListViewController.Configuration(
      sessionID: session.id, historyGeneration: 0, entries: TranscriptEntry.build(from: items),
      hasEarlierItems: false, isLoadingEarlier: false, earlierHistoryError: nil, isLoading: false,
      isRunning: false, hasPendingRequests: false, isDraft: false, queuedInputs: [], sentItemID: nil, sendGeneration: 0
    )
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let controller = TranscriptListViewController(
      store: store, configuration: configuration, composerHeight: 80,
      scrollEdgeBridge: SessionScrollEdgeBridge(), top: .init(), reduceMotion: true,
      setShowsJumpButton: { _ in }, dismissKeyboard: {}, onPreviewImage: { _ in }
    )
    let window = UIWindow(windowScene: scene)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    controller.view.layoutIfNeeded()
    return (controller, configuration, try XCTUnwrap(controller.view as? UICollectionView), window)
  }

  @MainActor
  private static func runListBenchmarks(
    initialItems: [OpenCodeTranscriptItem],
    allItems: [OpenCodeTranscriptItem]
  ) async throws {
    let handle = try makeListHarness(items: allItems)
    defer { handle.window.isHidden = true }
    let start = DispatchTime.now().uptimeNanoseconds
    handle.controller.view.setNeedsLayout()
    handle.controller.view.layoutIfNeeded()
    handle.list.layoutIfNeeded()
    let layoutMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    print(String(format: "METRIC list_collapsed_full_layout_ms=%.3f content_height=%.0f", layoutMs, handle.list.contentSize.height))

    let entries = TranscriptEntry.build(from: allItems)
    guard let big = entries.compactMap({ entry -> (String, [OpenCodeTranscriptItem])? in
      if case let .toolGroup(id, tools) = entry { return (id, tools) }
      return nil
    }).max(by: { $0.1.count < $1.1.count }) else { return }
    let entry = TranscriptEntry.toolGroup(id: big.0, tools: big.1)
    let stableID = handle.controller.visit.entryStableIDs[entry.id] ?? entry.id

    let openStart = DispatchTime.now().uptimeNanoseconds
    handle.controller.disclosure.toggle(\.toolGroups, stableID, in: entry.id, playHaptic: false)
    handle.list.layoutIfNeeded()
    let openMs = Double(DispatchTime.now().uptimeNanoseconds - openStart) / 1_000_000
    let expandedHeight = handle.list.contentSize.height
    print(String(format: "METRIC list_expand_group_ms=%.3f content_height=%.0f", openMs, expandedHeight))

    // Scroll away and back so the giant expanded cell is dequeued and hosted
    // again: the hitch a reader feels when scrolling through Code Mode turns.
    let itemIDs = handle.controller.dataSource.snapshot().itemIdentifiers
    if let bigIndex = itemIDs.firstIndex(where: { itemID in
      if case let .message(id) = itemID { return id == stableID }
      return false
    }), itemIDs.count > 1 {
      func scroll(_ index: Int, top: Bool, settle: Bool = true) {
        handle.list.scrollToItem(at: IndexPath(item: index, section: 0), at: top ? .top : .bottom, animated: false)
        handle.list.layoutIfNeeded()
        if settle {
          RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
          handle.list.layoutIfNeeded()
        }
      }
      func pump() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        handle.list.layoutIfNeeded()
      }
      scroll(itemIDs.count - 1, top: false)
      var samples: [Double] = []
      for _ in 0..<3 {
        scroll(itemIDs.count - 1, top: false)
        let start = DispatchTime.now().uptimeNanoseconds
        scroll(bigIndex, top: true, settle: false)
        samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        pump()
      }
      samples.sort()
      print(String(format: "METRIC list_scroll_return_expanded_ms=%.3f min=%.3f", samples[samples.count / 2], samples.first ?? 0))
    }

    let rows = InlineToolRow.rows(big.1)
    if let row = rows.first(where: { $0.kind.isScript }) ?? rows.first {
      let rowStart = DispatchTime.now().uptimeNanoseconds
      handle.controller.disclosure.toggle(\.tools, row.id, in: entry.id, playHaptic: false)
      handle.list.layoutIfNeeded()
      let rowMs = Double(DispatchTime.now().uptimeNanoseconds - rowStart) / 1_000_000
      print(String(format: "METRIC list_expand_row_in_group_ms=%.3f content_height=%.0f", rowMs, handle.list.contentSize.height))
      handle.controller.disclosure.toggle(\.tools, row.id, in: entry.id, playHaptic: false)
      handle.list.layoutIfNeeded()
    }

    let closeStart = DispatchTime.now().uptimeNanoseconds
    handle.controller.disclosure.toggle(\.toolGroups, stableID, in: entry.id, playHaptic: false)
    handle.list.layoutIfNeeded()
    let closeMs = Double(DispatchTime.now().uptimeNanoseconds - closeStart) / 1_000_000
    print(String(format: "METRIC list_collapse_group_ms=%.3f content_height=%.0f", closeMs, handle.list.contentSize.height))
  }
}

private extension InlineToolRow.Kind {
  var isScript: Bool {
    if case .script = self { return true }
    return false
  }
}
