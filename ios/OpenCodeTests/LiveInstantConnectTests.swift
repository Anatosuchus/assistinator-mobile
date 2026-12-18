import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

struct LiveInstantConnectTests {
  private let ticket = LiveInstantConnect.Ticket(id: "conn_1", expiresAt: 2_000, transport: .init(sdp: "v=0 prepared"))

  @Test func preparingSendsTheOfferOnTheEventChannelWithTheModelAlone() throws {
    let body = try LiveInstantConnect.requestBody(offer: "v=0\r\n", session: LiveInstantConnect.preparedSession)
    let json = try JSONDecoder().decode(RealtimeJSON.self, from: body)
    #expect(json["transport"]?["type"] == .string("webrtc"))
    #expect(json["transport"]?["sdp"] == .string("v=0\r\n"))
    #expect(json["transport"]?["dcid"] == .number(Double(LiveRTC.dataChannelID)), "the same dcid on prepare and refresh keeps the ticket")
    #expect(json["session"] == .object(["model": .string("gpt-live-1.2")]), "a session makes it start by itself once activated")
  }

  @Test func refreshingCarriesTheCallsSessionWithoutAnAudioFormat() throws {
    let config = LiveSessionConfig(instructions: "Be concise.", input: [LiveInputMessage(role: .user, text: "Hi")])
    let body = try LiveInstantConnect.requestBody(offer: "v=0", session: config.sessionPayload(includeAudioFormat: false))
    let json = try JSONDecoder().decode(RealtimeJSON.self, from: body)
    #expect(json["session"]?["model"] == .string("gpt-live-1.2"))
    #expect(json["session"]?["instructions"] == .string("Be concise."))
    #expect(json["session"]?["audio"]?["format"] == nil)
    #expect(json["session"]?["input"] != nil)
  }

  @Test func requestsGoToConnectionsAndTheTicketsOwnAddress() {
    let prepare = LiveInstantConnect.request(apiKey: "sk-test", body: Data("{}".utf8))
    #expect(prepare.url?.absoluteString == "https://api.openai.com/v1/live/connections")
    #expect(prepare.httpMethod == "POST")
    #expect(prepare.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
    #expect(prepare.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(prepare.httpBody == Data("{}".utf8))
    let refresh = LiveInstantConnect.request(ticketID: "conn_1", apiKey: "sk-test", body: Data())
    #expect(refresh.url?.absoluteString == "https://api.openai.com/v1/live/connections/conn_1")
  }

  @Test func ticketsDecodeAndGoStaleBeforeTheyExpire() throws {
    let data = Data(#"{"id":"conn_1","expires_at":2000,"transport":{"type":"webrtc","sdp":"v=0 prepared"}}"#.utf8)
    #expect(try JSONDecoder().decode(LiveInstantConnect.Ticket.self, from: data) == ticket)
    #expect(ticket.isFresh(at: Date(timeIntervalSince1970: 1_900)))
    #expect(!ticket.isFresh(at: Date(timeIntervalSince1970: 2_000 - LiveInstantConnect.expiryMargin)), "too close to expiry to start a call on")
    #expect(!ticket.isFresh(at: Date(timeIntervalSince1970: 2_100)))
  }

  @Test func aRefreshKeepsTheAnswerReplacesItOrSaysTheTicketIsGone() throws {
    #expect(try LiveInstantConnect.refresh(status: 200, data: Data(), prepared: ticket) == .answer("v=0 prepared"))
    let replacement = Data(#"{"id":"conn_2","expires_at":3000,"transport":{"sdp":"v=0 replacement"}}"#.utf8)
    #expect(try LiveInstantConnect.refresh(status: 201, data: replacement, prepared: ticket) == .answer("v=0 replacement"))
    #expect(try LiveInstantConnect.refresh(status: 404, data: Data(), prepared: ticket) == .gone)
    #expect(try LiveInstantConnect.refresh(status: 410, data: Data(), prepared: ticket) == .gone)
  }

  @Test func aRefusedRefreshIsTheServiceRefusingTheCall() {
    let data = Data(#"{"error":{"message":"Incorrect API key provided."}}"#.utf8)
    #expect(throws: LiveRTCRejected(status: 401, message: "Incorrect API key provided.")) {
      try LiveInstantConnect.refresh(status: 401, data: data, prepared: ticket)
    }
  }

  @Test func coolingTheWarmerClosesThePreparedTicket() {
    let cooled = LockIsolated(0)
    let warmer = LiveSocketWarmer(warmRTC: { _ in }, coolRTC: { cooled.withValue { $0 += 1 } })
    warmer.cool()
    #expect(cooled.value == 1)
  }
}
