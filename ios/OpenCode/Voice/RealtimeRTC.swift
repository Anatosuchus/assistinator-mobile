import Foundation

/// The Realtime engine over WebRTC (`POST /v1/realtime/calls`): the same
/// transport as GPT-Live's, with Realtime's events on the data channel.
nonisolated enum RealtimeRTC {
  static let callsURL = URL(string: "https://api.openai.com/v1/realtime/calls")!

  static func connect(apiKey: String, config: RealtimeSessionConfig) async throws -> RealtimeConnection {
    let setup = VoiceRTCSetup(
      engine: "Realtime",
      request: { sdp in try request(apiKey: apiKey, config: config, sdp: sdp) },
      answer: { data in String(decoding: data, as: UTF8.self) },
      exchange: config.serverVoice.map { server in
        let model = config.model
        let sessionPayload = config.sessionPayload(includeAudioFormat: false)
        let dcid = Int(LiveRTC.dataChannelID)
        let fn: @Sendable (String) async throws -> String = { sdp in
          try await VoiceBrokerTransport(server: server).exchange(
            model: model,
            session: sessionPayload,
            sdp: sdp,
            dcid: dcid
          )
        }
        return fn
      },
      closeMessage: nil,
      startedType: "session.created",
      closedType: nil
    )
    let session = try await VoiceRTCSession.open(setup)
    let events = session.eventStream(initial: RealtimeRTCSpeech()) { speech, signal -> RealtimeServerEvent? in
      switch signal {
      case let .message(data):
        speech.observe(data)
        return try? RealtimeServerEvent.decode(data)
      case let .audio(pcm):
        return speech.event(for: pcm)
      case let .linkQuality(poor):
        return .linkQuality(poor: poor)
      }
    }
    return RealtimeConnection(
      events: events,
      send: { command in
        switch command {
        case let .appendAudio(pcm):
          try session.deliverAudio(pcm)
        case let .sessionUpdate(config):
          try session.sendJSON(try JSONEncoder().encode(config.sessionUpdate(includeAudioFormat: false)))
        default:
          try session.sendJSON(try command.encoded())
        }
      },
      close: { await session.close() }
    )
  }

  /// A multipart form with our SDP offer and the session, and the
  /// pre-negotiated event channel's id in the query.
  static func request(apiKey: String, config: RealtimeSessionConfig, sdp: String) throws -> URLRequest {
    var components = URLComponents(url: callsURL, resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: "dcid", value: String(LiveRTC.dataChannelID))]
    var request = URLRequest(url: components.url!)
    request.httpMethod = "POST"
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    let boundary = "opencode-\(UUID().uuidString)"
    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    let session = String(decoding: try JSONEncoder().encode(config.sessionPayload(includeAudioFormat: false)), as: UTF8.self)
    var body = ""
    for (name, value) in [("sdp", sdp), ("session", session)] {
      body += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
    }
    body += "--\(boundary)--\r\n"
    request.httpBody = Data(body.utf8)
    return request
  }
}

/// Which pulled audio is the agent speaking. Over WebRTC the service says
/// when its output starts and stops (`output_audio_buffer.*`) instead of
/// sending audio events, so speech is tagged with the response and item
/// being spoken, as `response.output_audio.delta` was, for barge-in and
/// playback tracking. A short tail after it stops lets the jitter buffer's
/// last words through; a cleared buffer (barge-in) has none.
nonisolated struct RealtimeRTCSpeech: Equatable, Sendable {
  static let tailMilliseconds = 200

  private(set) var speaking = false
  private(set) var responseID: String?
  private(set) var itemID: String?
  private var tail = 0

  private struct Peek: Decodable {
    struct Response: Decodable { var id: String? }
    struct Item: Decodable {
      var id: String?
      var type: String?
    }
    var type: String
    var response_id: String?
    var item_id: String?
    var response: Response?
    var item: Item?
  }

  mutating func observe(_ data: Data) {
    guard let peek = try? JSONDecoder().decode(Peek.self, from: data) else { return }
    switch peek.type {
    case "response.created":
      responseID = peek.response?.id ?? responseID
    case "response.output_item.added":
      if peek.item?.type == "message", let id = peek.item?.id { itemID = id }
    case "response.output_audio_transcript.delta":
      if let id = peek.item_id { itemID = id }
    case "output_audio_buffer.started":
      speaking = true
      tail = 0
      if let id = peek.response_id { responseID = id }
    case "output_audio_buffer.stopped":
      if speaking { tail = Self.tailMilliseconds }
      speaking = false
    case "output_audio_buffer.cleared":
      speaking = false
      tail = 0
    default:
      break
    }
  }

  mutating func event(for pcm: Data) -> RealtimeServerEvent? {
    if !speaking {
      guard tail > 0 else { return nil }
      tail -= max(1, pcm.count / 2 * 1_000 / Int(PCM.sampleRate))
    }
    return .outputAudio(responseID: responseID, itemID: itemID, pcm: pcm)
  }
}
