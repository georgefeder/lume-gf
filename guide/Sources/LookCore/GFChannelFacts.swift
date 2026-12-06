import Foundation

/// One channel as Lume GF's own server measures it (Georgs, 6 Dec 2026: "sync this order with Oracle so you're getting
/// the right details about each channel ... highest quality, English commentary"). The server probes its channels and
/// serves what it found next to the playlist, keyed by each channel's stream id; the game sheet's order
/// (`GFSportsChannelFacts.measured(by:region:)`) puts it ahead of what names and guide lines claim. Every field may be
/// missing, and one of an unexpected type is dropped alone, never the channel or the file.
nonisolated struct GFServerChannelFacts: Codable, Hashable, Sendable {
    /// The commentary's language, ISO 639-1 ("en").
    var lang: String?
    /// The picture's measured height in pixels.
    var height: Int?
    /// The measured frame rate.
    var fps: Double?
    var interlaced: Bool?
    /// The last probe played real video; false: no picture or a holding screen.
    var ok: Bool?
    /// The channel's place inside its category, 1 = best known.
    var rank: Int?
    /// Its category's country, ISO 3166 ("GB").
    var country: String?
    /// The channel's number now.
    var num: Int?
    /// One game's own channel, which shows a holding screen until the game starts.
    var event: Bool?

    init(
        lang: String? = nil, height: Int? = nil, fps: Double? = nil, interlaced: Bool? = nil, ok: Bool? = nil,
        rank: Int? = nil, country: String? = nil, num: Int? = nil, event: Bool? = nil
    ) {
        self.lang = lang
        self.height = height
        self.fps = fps
        self.interlaced = interlaced
        self.ok = ok
        self.rank = rank
        self.country = country
        self.num = num
        self.event = event
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys) -> T? {
            (try? fields.decodeIfPresent(T.self, forKey: key)) ?? nil
        }
        func whole(_ key: CodingKeys) -> Int? {
            let number: Double? = field(key)
            return number.flatMap { $0.isFinite && abs($0) < 1e9 ? Int($0.rounded()) : nil }
        }
        lang = field(.lang)
        height = whole(.height)
        fps = field(.fps)
        interlaced = field(.interlaced)
        ok = field(.ok)
        rank = whole(.rank)
        country = field(.country)
        num = whole(.num)
        event = field(.event)
    }

    /// `GFSportsChannelFacts.picture` for the measured height; nil when not measured.
    var pictureRank: Int? {
        guard let height, height >= 100 else { return nil }
        if height >= 1800 { return 4 }
        if height >= 1000 { return 3 }
        if height >= 700 { return 2 }
        return 0
    }

    /// `GFSportsChannelFacts.motion` for the measured frame rate.
    var motion: Int {
        guard let fps, fps > 0 else { return 1 }
        if fps >= 45 { return 2 }
        return fps >= 20 ? 1 : 0
    }

    /// No picture at the last probe. Not for a game's own channel: its holding screen before the game is no fault.
    var isDead: Bool {
        ok == false && event != true
    }
}

/// The server's whole file: `{"version": 1, "generated": "…", "channels": {"<stream id>": {…}}}`.
nonisolated enum GFChannelFactsFile {
    static let version = 1

    /// The channels by stream id; nil for anything that is not such a file (an Xtream panel without it answers its
    /// own JSON, a login error, an HTML page) or one of another version.
    static func decode(_ data: Data) -> [Int: GFServerChannelFacts]? {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == version else { return nil }
        var facts = [Int: GFServerChannelFacts](minimumCapacity: file.channels.count)
        for (key, entry) in file.channels {
            if let id = Int(key), let channel = entry.facts { facts[id] = channel }
        }
        return facts
    }

    private struct File: Decodable {
        let version: Int
        let channels: [String: Entry]
    }

    /// One channel, or nothing when its value is no object.
    private struct Entry: Decodable {
        let facts: GFServerChannelFacts?

        init(from decoder: Decoder) throws {
            facts = try? GFServerChannelFacts(from: decoder)
        }
    }
}

nonisolated extension GFSportsLanguage {
    /// The server's language code as a verdict: nil when it has none or one that names no language ("und", "mul").
    static func ofServerCode(_ code: String?) -> Int? {
        guard let code = code?.trimmingCharacters(in: .whitespaces).lowercased(), !code.isEmpty else { return nil }
        if ["und", "mul", "zxx", "mis", "qaa"].contains(code) { return nil }
        let base = code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? code
        return base == "en" || base == "eng" ? english : other
    }
}

nonisolated extension GFSportsChannelFacts {
    /// These facts with what the server measured in place of what the channel's name and guide line claim: the
    /// picture's height, the frame rate, interlacing, a dead stream, the place in its category, and whether its
    /// country is `region` (the device's, "GB"). The language is decided before (`GFSportsLanguage.verdict`): a guide
    /// line that says the commentary's language outranks the server's.
    func measured(by server: GFServerChannelFacts?, region: String?) -> GFSportsChannelFacts {
        guard let server else { return self }
        var facts = self
        if let picture = server.pictureRank { facts.picture = picture }
        facts.motion = server.motion
        facts.progressive = server.interlaced != true
        facts.dead = server.isDead
        facts.rank = server.rank.flatMap { $0 > 0 ? $0 : nil }
        if let country = server.country, let region, !region.isEmpty {
            facts.local = country.caseInsensitiveCompare(region) == .orderedSame
        }
        return facts
    }
}
