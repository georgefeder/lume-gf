import Foundation
import OSLog
import SwiftData
import Synchronization

/// Lume GF: the server's measured facts about every channel (`GFServerChannelFacts`), per playlist, for the game
/// sheet's order (`SportsChannelResolver.gfFacts`). Lume GF's own server builds the file next to the playlist
/// (`player_api.php?action=get_channel_facts`, with the playlist's own login); a server without it answers something
/// that is no such file, and its playlist simply has none. The last file is kept in Caches, so a launch has the facts
/// at once; with the app open the server is asked again at most hourly (`GuideScheduler`), only if changed (ETag).
/// The address carries the login: it is never logged.
nonisolated final class GFChannelFactsStore: Sendable {
    static let shared = GFChannelFactsStore()
    /// The server rebuilds the file hourly.
    static let checkEvery: TimeInterval = 3600
    /// A check that could not reach the server (offline, a server error) is tried again sooner.
    static let retryAfter: TimeInterval = 10 * 60

    /// One Xtream playlist's server and login, copied out of the store.
    struct Source: Sendable, Equatable {
        let playlistID: UUID
        let serverURL: String
        let username: String
        let password: String
    }

    private struct Entry {
        var facts: [Int: GFServerChannelFacts]?
        var etag: String?
        /// The kept file was read (or there was none).
        var loaded = false
        /// One caller is reading the kept file: the others go on without it rather than read it a second time.
        var loading = false
        var nextCheck: Date?
    }

    private struct State {
        var entries: [UUID: Entry] = [:]
        /// Bumped whenever a playlist's facts change: part of the resolver's cache key.
        var generation = 0
        var checking = false
    }

    private let state = Mutex(State())
    private let directory: URL
    private let session: URLSession

    init(directory: URL? = nil, session: URLSession? = nil) {
        self.directory = directory ?? URL.cachesDirectory.appending(path: "GFChannelFacts", directoryHint: .isDirectory)
        self.session = session ?? Self.makeSession()
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil // the ETag is ours, kept with the file
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.httpAdditionalHeaders = ["User-Agent": lumeCatalogUserAgent] // as Lume's own Xtream requests
        return URLSession(configuration: config)
    }

    /// Changes whenever any playlist's facts change.
    var generation: Int {
        state.withLock { $0.generation }
    }

    /// The server's facts for one channel of one playlist; nil when the playlist has none or not for this channel.
    func facts(playlistID: UUID, streamId: Int) -> GFServerChannelFacts? {
        loadIfNeeded(playlistID)
        return state.withLock { $0.entries[playlistID]?.facts?[streamId] }
    }

    /// Asks every Xtream playlist's server whose check is due for a newer file, off the caller; returns at once.
    func refreshIfDue(container: ModelContainer) {
        let begins = state.withLock { state -> Bool in
            guard !state.checking else { return false }
            state.checking = true
            return true
        }
        guard begins else { return }
        Task.detached(priority: .utility) {
            await self.refreshDue(sources: Self.sources(in: container), now: Date())
            self.state.withLock { $0.checking = false }
        }
    }

    /// Every Xtream playlist with a server and a login.
    static func sources(in container: ModelContainer) -> [Source] {
        // The literal, as Lume's own queries write it: `PlaylistSourceType` is main-actor code.
        let descriptor = FetchDescriptor<Playlist>(predicate: #Predicate { $0.sourceTypeRaw == "xtream" })
        let playlists = (try? ModelContext(container).fetch(descriptor)) ?? []
        return playlists.compactMap { playlist in
            guard !playlist.serverURL.isEmpty, !playlist.username.isEmpty else { return nil }
            return Source(playlistID: playlist.id, serverURL: playlist.serverURL, username: playlist.username,
                          password: playlist.password)
        }
    }

    /// Checks each source whose check is due, one after another; forgets the files of playlists that are gone.
    func refreshDue(sources: [Source], now: Date) async {
        removeFiles(except: Set(sources.map(\.playlistID)))
        for source in sources {
            guard !Task.isCancelled else { return }
            loadIfNeeded(source.playlistID) // its ETag first
            let due = state.withLock { ($0.entries[source.playlistID]?.nextCheck ?? .distantPast) <= now }
            guard due else { continue }
            let reached = await check(source)
            let next = now.addingTimeInterval(reached ? Self.checkEvery : Self.retryAfter)
            state.withLock { $0.entries[source.playlistID, default: Entry()].nextCheck = next }
        }
    }

    /// The facts file's address on a playlist's server (its login in the query, as every Xtream request has it).
    static func url(for source: Source) -> URL? {
        guard var components = URLComponents(string: source.serverURL) else { return nil }
        if !components.path.hasSuffix("/") { components.path.append("/") }
        components.path.append("player_api.php")
        components.queryItems = (components.queryItems ?? []) + [
            URLQueryItem(name: "username", value: source.username),
            URLQueryItem(name: "password", value: source.password),
            URLQueryItem(name: "action", value: "get_channel_facts")
        ]
        return components.url
    }

    /// One conditional download. False when the server could not be asked or failed, to try again sooner; an answer
    /// that is no facts file (a server without one, a login error) waits the usual hour.
    private func check(_ source: Source) async -> Bool {
        guard let url = Self.url(for: source) else { return true }
        var request = URLRequest(url: url)
        let etag = state.withLock { state in
            state.entries[source.playlistID].flatMap { $0.facts == nil ? nil : $0.etag }
        }
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            // the code alone: an error's description can carry the address, and the address the login
            Logger.network.info("Channel facts: check failed (\((error as NSError).code, privacy: .public))")
            return false
        }
        guard let http = response as? HTTPURLResponse else { return false }
        switch http.statusCode {
        case 304:
            return true
        case 200:
            guard let facts = GFChannelFactsFile.decode(data) else { return true }
            let newEtag = http.value(forHTTPHeaderField: "ETag")
            save(data, etag: newEtag, for: source.playlistID)
            install(facts, etag: newEtag, for: source.playlistID)
            Logger.network.info("Channel facts: \(facts.count, privacy: .public) channels")
            return true
        default:
            Logger.network.info("Channel facts: the server answered \(http.statusCode, privacy: .public)")
            return http.statusCode < 500
        }
    }

    /// Puts a playlist's facts in place, as a download does (and tests).
    func install(_ facts: [Int: GFServerChannelFacts], etag: String? = nil, for playlistID: UUID) {
        state.withLock { state in
            var entry = state.entries[playlistID] ?? Entry()
            entry.facts = facts
            entry.etag = etag
            entry.loaded = true
            state.entries[playlistID] = entry
            state.generation += 1
        }
    }

    /// Reads a playlist's kept file once, outside the lock (a few MB of JSON), by one caller at a time.
    private func loadIfNeeded(_ playlistID: UUID) {
        let claimed = state.withLock { state -> Bool in
            var entry = state.entries[playlistID] ?? Entry()
            guard !entry.loaded, !entry.loading else { return false }
            entry.loading = true
            state.entries[playlistID] = entry
            return true
        }
        guard claimed else { return }
        let facts = (try? Data(contentsOf: fileURL(playlistID))).flatMap(GFChannelFactsFile.decode)
        let etag = facts == nil ? nil : (try? String(contentsOf: etagURL(playlistID), encoding: .utf8))
        state.withLock { state in
            var entry = state.entries[playlistID] ?? Entry()
            entry.loading = false
            defer { state.entries[playlistID] = entry }
            guard !entry.loaded else { return } // a download came first
            entry.loaded = true
            if let facts {
                entry.facts = facts
                entry.etag = etag
                state.generation += 1
            }
        }
    }

    /// The file, then its ETag; a file that could not be written takes its old ETag with it, so the next launch
    /// never asks "changed since" for a file it doesn't have.
    private func save(_ data: Data, etag: String?, for playlistID: UUID) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL(playlistID), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: etagURL(playlistID))
            try? FileManager.default.removeItem(at: fileURL(playlistID))
            return
        }
        if let etag {
            try? Data(etag.utf8).write(to: etagURL(playlistID), options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: etagURL(playlistID))
        }
    }

    /// The kept files of playlists no longer in the catalogue.
    private func removeFiles(except kept: Set<UUID>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !kept.contains(id)
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func fileURL(_ playlistID: UUID) -> URL {
        directory.appending(path: "\(playlistID.uuidString).json", directoryHint: .notDirectory)
    }

    private func etagURL(_ playlistID: UUID) -> URL {
        directory.appending(path: "\(playlistID.uuidString).etag", directoryHint: .notDirectory)
    }
}
