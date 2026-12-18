import Dependencies
import Foundation
import Synchronization

/// GPT-Live Instant Connect (`POST /v1/live/connections`): while a session
/// screen warms the phone-key connection, a peer connection is set up, its
/// offer gathered, and OpenAI answers it ahead of time with a ticket. A call
/// that starts while the ticket is fresh refreshes it with the call's own
/// session (`POST /v1/live/connections/{id}`, which keeps the original
/// answer) and applies the saved answer: ICE checks activate the ticket and
/// the session starts by itself. Preparing or refreshing a ticket isn't
/// billed; only an activated session is.
///
/// The call's session can't be prepared ahead (its instructions, recent
/// messages and ear state are only known at the tap), so the ticket is
/// prepared with the model alone and the refresh carries the rest. That's one
/// HTTP round trip at the tap, as before, but no peer setup, offer or ICE
/// gathering, and no session to create on OpenAI's side.
nonisolated enum LiveInstantConnect {
  static let connectionsURL = URL(string: "https://api.openai.com/v1/live/connections")!
  /// A ticket this close to its expiry is replaced rather than used.
  static let expiryMargin: TimeInterval = 15

  /// A connection prepared ahead of a call, for one key.
  struct Prepared: Sendable {
    var apiKey: String
    /// The offer the ticket answers, sent again on refresh.
    var offer: String
    var ticket: Ticket
    var session: VoiceRTCSession

    func isUsable(apiKey: String, at now: Date) -> Bool {
      self.apiKey == apiKey && ticket.isFresh(at: now) && !session.isFinished
    }
  }

  /// `POST /v1/live/connections`'s answer: no session ID until it's activated.
  struct Ticket: Decodable, Equatable, Sendable {
    struct Transport: Decodable, Equatable, Sendable { var sdp: String }
    var id: String
    /// Unix seconds.
    var expiresAt: TimeInterval
    var transport: Transport

    enum CodingKeys: String, CodingKey {
      case id
      case expiresAt = "expires_at"
      case transport
    }

    func isFresh(at now: Date) -> Bool {
      expiresAt - now.timeIntervalSince1970 > LiveInstantConnect.expiryMargin
    }
  }

  /// What refreshing a ticket at the tap says.
  enum Refresh: Equatable, Sendable {
    /// Use this answer with the prepared peer connection.
    case answer(String)
    /// The ticket is gone (expired or used): create a session as usual.
    case gone
  }

  /// The ticket's session until the call refreshes it: the model alone.
  static var preparedSession: RealtimeJSON {
    .object(["model": .string(LiveSessionConfig.defaultModel)])
  }

  /// Lab runs talk to stand-in servers, which have no tickets.
  static var isLabRun: Bool {
#if DEBUG
    VoiceLabDemo.liveRTCURL != nil || VoiceLabDemo.liveURL != nil || VoiceLabDemo.realtimeURL != nil
#else
    false
#endif
  }

  /// The body of a prepare or refresh: the offer on the pre-negotiated event
  /// channel (the same `dcid` both times, or the refresh replaces the ticket)
  /// and the session, so it starts by itself once activated.
  static func requestBody(offer: String, session: RealtimeJSON) throws -> Data {
    let body: RealtimeJSON = .object([
      "transport": .object([
        "type": .string("webrtc"),
        "sdp": .string(offer),
        "dcid": .number(Double(LiveRTC.dataChannelID)),
      ]),
      "session": session,
    ])
    return try JSONEncoder().encode(body)
  }

  static func request(ticketID: String? = nil, apiKey: String, body: Data) -> URLRequest {
    var request = URLRequest(url: ticketID.map { connectionsURL.appending(path: $0) } ?? connectionsURL)
    request.httpMethod = "POST"
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = body
    request.timeoutInterval = 15
    return request
  }

  /// A refresh's response: 200 keeps the ticket's answer, 201 replaces the
  /// ticket and answers the offer just sent (the same peer's), 404 or 410
  /// means it's gone. Anything else is the service refusing the call.
  static func refresh(status: Int, data: Data, prepared: Ticket) throws -> Refresh {
    switch status {
    case 200: return .answer(prepared.transport.sdp)
    case 201: return .answer(try JSONDecoder().decode(Ticket.self, from: data).transport.sdp)
    case 404, 410: return .gone
    default: throw LiveRTC.rejection(status: status, data: data)
    }
  }

  /// Sets up a peer connection and has OpenAI answer its offer.
  static func prepare(apiKey: String) async throws -> Prepared {
    let setup = LiveRTC.setup(request: { _ in
      // Answered by the ticket, never by a session request.
      throw RealtimeClientError.closed("Couldn’t set up the voice connection.")
    })
    let (session, offer) = try await VoiceRTCSession.prepare(setup)
    do {
      let request = request(apiKey: apiKey, body: try requestBody(offer: offer, session: preparedSession))
      let (data, response) = try await URLSession.shared.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard status == 200 || status == 201 else { throw LiveRTC.rejection(status: status, data: data) }
      let ticket = try JSONDecoder().decode(Ticket.self, from: data)
      return Prepared(apiKey: apiKey, offer: offer, ticket: ticket, session: session)
    } catch {
      await session.close()
      throw error
    }
  }

  /// Starts the call on a prepared connection: refreshes its ticket with the
  /// call's session and activates it. Nil when the ticket was gone, so the
  /// caller creates a session as usual.
  static func connect(_ prepared: Prepared, apiKey: String, config: LiveSessionConfig) async throws -> VoiceRTCSession? {
    @Dependency(\.voiceCallLog) var voiceCallLog
    let session = prepared.session
    session.restartClock()
    do {
      let body = try requestBody(offer: prepared.offer, session: config.sessionPayload(includeAudioFormat: false))
      let request = request(ticketID: prepared.ticket.id, apiKey: apiKey, body: body)
      let (data, response) = try await URLSession.shared.data(for: request)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      switch try refresh(status: status, data: data, prepared: prepared.ticket) {
      case .gone:
        voiceCallLog.noteCurrent(.audio, "GPT-Live Instant Connect ticket was gone (HTTP \(status)); creating a session")
        await session.close()
        return nil
      case let .answer(answer):
        voiceCallLog.noteCurrent(.audio, "GPT-Live Instant Connect: applying the prepared answer")
        try await session.activate(answer: answer)
        return session
      }
    } catch {
      await session.close()
      throw error
    }
  }
}

/// Holds at most one prepared connection. `prepare` is called on every warm
/// pass, so it keeps a usable ticket and prepares only when there's none.
nonisolated final class LiveInstantConnector: Sendable {
  private struct State {
    var prepared: LiveInstantConnect.Prepared?
    var preparing = false
    /// Bumped by `discard`, so a ticket prepared for a screen that's gone
    /// is closed instead of kept.
    var generation = 0
  }

  private let state = Mutex(State())
  private let make: @Sendable (String) async throws -> LiveInstantConnect.Prepared

  init(make: @escaping @Sendable (String) async throws -> LiveInstantConnect.Prepared = { try await LiveInstantConnect.prepare(apiKey: $0) }) {
    self.make = make
  }

  func prepare(apiKey: String, now: Date = Date()) {
    guard !LiveInstantConnect.isLabRun else { return }
    let generation: Int? = state.withLock { state in
      if state.preparing { return nil }
      if let prepared = state.prepared, prepared.isUsable(apiKey: apiKey, at: now) { return nil }
      state.preparing = true
      return state.generation
    }
    guard let generation else { return }
    Task {
      let ready = try? await make(apiKey)
      // The one it replaced, or itself when the screen went away meanwhile.
      let stale: LiveInstantConnect.Prepared? = state.withLock { state in
        state.preparing = false
        guard let ready, state.generation == generation else { return ready }
        defer { state.prepared = ready }
        return state.prepared
      }
      if let stale { await stale.session.close() }
    }
  }

  /// The prepared connection, if it's for this key and still usable; it's
  /// the caller's from here.
  func take(apiKey: String, now: Date = Date()) -> LiveInstantConnect.Prepared? {
    let taken = state.withLock { state in
      defer { state.prepared = nil }
      return state.prepared
    }
    guard let taken else { return nil }
    guard taken.isUsable(apiKey: apiKey, at: now) else {
      Task { await taken.session.close() }
      return nil
    }
    return taken
  }

  /// Closes the prepared connection: the session screen went away.
  func discard() {
    let old = state.withLock { state in
      state.generation += 1
      defer { state.prepared = nil }
      return state.prepared
    }
    if let old { Task { await old.session.close() } }
  }
}

nonisolated struct LiveInstantConnectClient: Sendable {
  var prepare: @Sendable (_ apiKey: String) -> Void
  var take: @Sendable (_ apiKey: String) -> LiveInstantConnect.Prepared?
  var discard: @Sendable () -> Void
}

nonisolated extension LiveInstantConnectClient: DependencyKey {
  static let liveValue: Self = {
    let connector = LiveInstantConnector()
    return Self(
      prepare: { connector.prepare(apiKey: $0) },
      take: { connector.take(apiKey: $0) },
      discard: { connector.discard() }
    )
  }()
  static let testValue = Self(prepare: { _ in }, take: { _ in nil }, discard: {})
}

nonisolated extension DependencyValues {
  var liveInstantConnect: LiveInstantConnectClient {
    get { self[LiveInstantConnectClient.self] }
    set { self[LiveInstantConnectClient.self] = newValue }
  }
}
