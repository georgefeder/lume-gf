import Foundation
@testable import Lume
import Testing

/// Canned answers with headers (an ETag), per host, counting what each host was asked. Never registered globally.
final nonisolated class GFFactsStubProtocol: URLProtocol {
    struct Answer {
        var status = 200
        var body = ""
        var headers: [String: String] = [:]
        /// Fails the request as if offline.
        var offline = false
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var answers: [String: Answer] = [:]
    private nonisolated(unsafe) static var asked: [String: [URLRequest]] = [:]

    static func answer(host: String, with answer: Answer) {
        lock.withLock { answers[host] = answer }
    }

    static func requests(host: String) -> [URLRequest] {
        lock.withLock { asked[host] ?? [] }
    }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GFFactsStubProtocol.self]
        return URLSession(configuration: config)
    }

    // swiftlint:disable:next static_over_final_class
    override class func canInit(with _: URLRequest) -> Bool {
        true
    }

    // swiftlint:disable:next static_over_final_class
    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let host = request.url?.host() ?? ""
        let answer = Self.lock.withLock {
            Self.asked[host, default: []].append(request)
            return Self.answers[host]
        }
        guard let answer, !answer.offline, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil,
                                             headerFields: answer.headers)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// The server's channel facts on the device (build 154): asked only if changed, kept across launches, nothing from a
/// server without them, a failed check tried again sooner.
struct GFChannelFactsStoreTests {
    private let file = """
    {"version":1,"generated":"2026-12-06T17:10:00Z","channels":{
      "17":{"lang":"en","height":2160,"fps":50,"interlaced":false,"ok":true,"rank":2,"country":"GB","num":101},
      "18":{"lang":"ar","height":1080,"fps":25,"interlaced":true,"ok":false,"rank":9,"country":"QA","num":102}
    }}
    """

    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("gf-facts-\(UUID().uuidString)")
    }

    private func source(host: String) -> GFChannelFactsStore.Source {
        GFChannelFactsStore.Source(playlistID: UUID(), serverURL: "http://\(host):9191", username: "viewer",
                                   password: "secret")
    }

    @Test func `the file's address is the playlist's player API with its login`() throws {
        let url = try #require(GFChannelFactsStore.url(for: GFChannelFactsStore.Source(
            playlistID: UUID(), serverURL: "https://tv.example.org/base", username: "a b", password: "p&q"
        )))
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.path == "/base/player_api.php")
        #expect(parts.queryItems == [
            URLQueryItem(name: "username", value: "a b"), URLQueryItem(name: "password", value: "p&q"),
            URLQueryItem(name: "action", value: "get_channel_facts")
        ])
    }

    @Test func `downloaded once, then asked only if changed, and kept for the next launch`() async throws {
        let host = "facts-\(UUID().uuidString.prefix(8).lowercased()).test"
        let source = source(host: host)
        let folder = directory()
        let store = GFChannelFactsStore(directory: folder, session: GFFactsStubProtocol.makeSession())
        GFFactsStubProtocol.answer(host: host, with: .init(body: file, headers: ["ETag": "\"v1\""]))
        let now = Date()
        let before = store.generation

        await store.refreshDue(sources: [source], now: now)
        let channel = try #require(store.facts(playlistID: source.playlistID, streamId: 17))
        #expect(channel.height == 2160 && channel.lang == "en" && channel.rank == 2)
        #expect(store.facts(playlistID: source.playlistID, streamId: 18)?.ok == false)
        #expect(store.facts(playlistID: source.playlistID, streamId: 99) == nil)
        #expect(store.generation != before)
        #expect(GFFactsStubProtocol.requests(host: host).first?.value(forHTTPHeaderField: "If-None-Match") == nil)

        // within the hour: not asked again
        await store.refreshDue(sources: [source], now: now.addingTimeInterval(30 * 60))
        #expect(GFFactsStubProtocol.requests(host: host).count == 1)

        // an hour on: asked with the ETag, and "unchanged" keeps the facts
        GFFactsStubProtocol.answer(host: host, with: .init(status: 304))
        let unchanged = store.generation
        await store.refreshDue(sources: [source], now: now.addingTimeInterval(61 * 60))
        #expect(GFFactsStubProtocol.requests(host: host).count == 2)
        #expect(GFFactsStubProtocol.requests(host: host).last?.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
        #expect(store.facts(playlistID: source.playlistID, streamId: 17)?.height == 2160)
        #expect(store.generation == unchanged)

        // the next launch reads the kept file, and its ETag goes with the first check
        let relaunched = GFChannelFactsStore(directory: folder, session: GFFactsStubProtocol.makeSession())
        #expect(relaunched.facts(playlistID: source.playlistID, streamId: 17)?.country == "GB")
        await relaunched.refreshDue(sources: [source], now: now)
        #expect(GFFactsStubProtocol.requests(host: host).last?.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
    }

    @Test func `a server without the file gives no facts, and is asked again in an hour`() async {
        let host = "plain-\(UUID().uuidString.prefix(8).lowercased()).test"
        let source = source(host: host)
        let store = GFChannelFactsStore(directory: directory(), session: GFFactsStubProtocol.makeSession())
        GFFactsStubProtocol.answer(host: host, with: .init(body: #"{"user_info":{"auth":1},"server_info":{}}"#))
        let now = Date()
        let before = store.generation

        await store.refreshDue(sources: [source], now: now)
        #expect(store.facts(playlistID: source.playlistID, streamId: 17) == nil)
        #expect(store.generation == before)
        await store.refreshDue(sources: [source], now: now.addingTimeInterval(30 * 60))
        #expect(GFFactsStubProtocol.requests(host: host).count == 1)
        await store.refreshDue(sources: [source], now: now.addingTimeInterval(61 * 60))
        #expect(GFFactsStubProtocol.requests(host: host).count == 2)
    }

    @Test func `a check that fails is tried again after ten minutes, keeping what it had`() async {
        let host = "flaky-\(UUID().uuidString.prefix(8).lowercased()).test"
        let source = source(host: host)
        let store = GFChannelFactsStore(directory: directory(), session: GFFactsStubProtocol.makeSession())
        GFFactsStubProtocol.answer(host: host, with: .init(body: file, headers: ["ETag": "\"v1\""]))
        let now = Date()
        await store.refreshDue(sources: [source], now: now)

        GFFactsStubProtocol.answer(host: host, with: .init(offline: true))
        await store.refreshDue(sources: [source], now: now.addingTimeInterval(61 * 60))
        #expect(store.facts(playlistID: source.playlistID, streamId: 17)?.height == 2160)
        await store.refreshDue(sources: [source], now: now.addingTimeInterval(66 * 60))
        #expect(GFFactsStubProtocol.requests(host: host).count == 2, "not within ten minutes")

        GFFactsStubProtocol.answer(host: host, with: .init(status: 503))
        await store.refreshDue(sources: [source], now: now.addingTimeInterval(72 * 60))
        #expect(GFFactsStubProtocol.requests(host: host).count == 3)
        await store.refreshDue(sources: [source], now: now.addingTimeInterval(83 * 60))
        #expect(GFFactsStubProtocol.requests(host: host).count == 4, "a server error is tried again sooner too")
        #expect(store.facts(playlistID: source.playlistID, streamId: 17)?.height == 2160)
    }
}
