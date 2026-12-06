import Foundation

/// What a game sheet knows about one channel it offers, beyond how the guide names the game (Georgs, 6 Dec 2026: on
/// Spurs v Arsenal, Sky Sports Main Event 4K sat near the bottom of about 30 channels; he wants "highest quality,
/// English commentary, you know, like known channels" first). Lume ranks the channels of one match tier by how many
/// guide fields name the teams, then by the programme start closest to kick-off: a 4K channel whose listing names the
/// teams only in its title, or whose build-up show starts early, went under any feed with a fuller listing.
nonisolated struct GFSportsChannelFacts: Codable, Hashable, Sendable {
    /// The programme the game matched is still on air at the start, not a build-up show that ends before it.
    var onAirAtStart: Bool
    /// The commentary's language (`GFSportsLanguage`): 1 English, 0 unknown, -1 another.
    var language: Int
    /// The picture the name or the guide line advertises: 4 UHD/4K, 3 FHD/1080p, 2 HD/720p, 1 not said, 0 SD.
    var picture: Int
    /// The channel's name holds a broadcaster ESPN lists for the game (mostly US networks: "NBC", "NBA TV").
    var namedBroadcaster: Bool
    /// The server's last probe found no picture or a holding screen (`GFServerChannelFacts.ok` false), outside an
    /// event channel, which shows one until its game starts.
    var dead = false
    /// The measured frame rate (`GFServerChannelFacts.motion`): 2 smooth (45 fps and up), 1 usual or not measured, 0
    /// under 20.
    var motion = 1
    /// Not measured as interlaced.
    var progressive = true
    /// The channel's country (from the server) is the device's region: among English feeds, the home one first.
    var local = false
    /// The channel's place inside its category on the server (1 = best known); nil when not known.
    var rank: Int? = nil

    /// Nothing known: Lume's own order decides.
    static let unknown = GFSportsChannelFacts(onAirAtStart: true, language: 0, picture: 1, namedBroadcaster: false)
}

/// The order of the channels inside one of Lume's match tiers. Lume's tiers stay as they are (a remembered pick, then
/// the teams in the title or sub-title, then split across them, then a conference's description, then the channel's
/// name), and so does its one-tap rule; inside a tier these facts come first, and Lume's score and start time break
/// the remaining ties.
nonisolated enum GFSportsChannelOrder {
    /// Whether `lhs` goes before `rhs` on their facts; nil when the facts don't tell them apart.
    ///
    /// A dead channel last (the server's probe saw no picture), whatever its guide says. Then on air at the start:
    /// every programme running at kick-off counts the same, so a build-up show that runs into the match isn't pushed
    /// down, and one that ends before it is. Then English, the picture, a smooth frame rate, progressive over
    /// interlaced, the home country's feed, the server's place in its category, and a broadcaster ESPN names.
    static func precedes(_ lhs: GFSportsChannelFacts, _ rhs: GFSportsChannelFacts) -> Bool? {
        if lhs.dead != rhs.dead { return rhs.dead }
        if lhs.onAirAtStart != rhs.onAirAtStart { return lhs.onAirAtStart }
        if lhs.language != rhs.language { return lhs.language > rhs.language }
        if lhs.picture != rhs.picture { return lhs.picture > rhs.picture }
        if lhs.motion != rhs.motion { return lhs.motion > rhs.motion }
        if lhs.progressive != rhs.progressive { return lhs.progressive }
        if lhs.local != rhs.local { return lhs.local }
        switch (lhs.rank, rhs.rank) {
        case let (left?, right?) where left != right: return left < right
        case (.some, nil): return true
        case (nil, .some): return false
        default: break
        }
        if lhs.namedBroadcaster != rhs.namedBroadcaster { return lhs.namedBroadcaster }
        return nil
    }
}

/// The commentary language a channel likely carries, read from what the guide line, the channel's name and its
/// category say. Generic: country codes and flags as IPTV lists write them, language words, country names.
nonisolated enum GFSportsLanguage {
    static let english = 1
    static let unknown = 0
    static let other = -1

    /// The language for one matched programme: what its guide line says ("English commentary", "[ENG]"), else what
    /// the server measured (`server`, from `ofServerCode`), else what the channel says (`channelVerdict`, from
    /// `ofChannel`).
    static func verdict(programme: String?, server: Int? = nil, channelVerdict: Int) -> Int {
        if let programme, let said = ofProgramme(programme) { return said }
        return server ?? channelVerdict
    }

    /// The channel's own language: its name's, else its category's, else unknown.
    static func ofChannel(name: String, category: String?, lexicon: GFSearchLexicon = .standard) -> Int {
        if let said = ofName(name, lexicon: lexicon) { return said }
        if let category, let said = ofName(category, lexicon: lexicon) { return said }
        return unknown
    }

    /// What a guide line says about its commentary, nil when it says nothing. Strict, because titles name countries
    /// and languages for other reasons ("French Open", "German Grand Prix", "Turkish Airlines EuroLeague", "ENG v
    /// AUS"): a language counts only next to a word about sound ("English commentary", "ENG audio"), after "in"
    /// ("commentary in Arabic"), or alone in brackets ("(English)", "[ENG]").
    static func ofProgramme(_ text: String, lexicon: GFSearchLexicon = .standard) -> Int? {
        if let said = ofBrackets(text, lexicon: lexicon) { return said }
        let words = GFSearchText.words(text)
        for (index, word) in words.enumerated() {
            let next = index + 1 < words.count ? words[index + 1] : nil
            let previous = index > 0 ? words[index - 1] : nil
            guard next.map(soundWords.contains) == true || previous == "in" else { continue }
            if let said = languageWords[word] { return said }
            if next.map(soundWords.contains) == true, let said = ofCode(word, lexicon: lexicon, strict: true) {
                return said
            }
        }
        return nil
    }

    /// What a channel or category name says about its language, nil when nothing: a flag ("🇬🇧 Sky Sports"), the
    /// code it starts with ("UK: Sky Sports", "AR | beIN"), a code or language alone in brackets ("beIN 1 (Arabic)"),
    /// a language word ("beIN Sports English"), a country's name ("NBA TV Canada").
    static func ofName(_ name: String, lexicon: GFSearchLexicon = .standard) -> Int? {
        let flags = flagCountries(name)
        if !flags.isEmpty, let said = ofCountries(Set(flags)) { return said }
        if let code = GFSearchText.leadingCode(name), let said = ofCode(code, lexicon: lexicon) { return said }
        if let said = ofBrackets(name, lexicon: lexicon) { return said }
        let all = GFSearchText.words(name)
        // "English Premier League", "French Open", "German Cup": a competition, not the commentary.
        let words = all.indices.filter { !namesCompetition(all, at: $0) }.map { all[$0] }
        let said = Set(words.compactMap { languageWords[$0] })
        if said.count == 1 { return said.first }
        let countries = lexicon.concepts(inWords: words)
            .filter { $0.utf8.count == 3 && $0.hasPrefix("#") }
            .map { String($0.dropFirst()) }
        return countries.isEmpty ? nil : ofCountries(Set(countries))
    }

    /// Whether `words[index]` starts a competition's name ("english premier league", "french open").
    static func namesCompetition(_ words: [String], at index: Int) -> Bool {
        guard index + 1 < words.count else { return false }
        let next = words[index + 1]
        if competitionWords.contains(next) { return true }
        guard index + 2 < words.count, ["premier", "super", "national"].contains(next) else { return false }
        return ["league", "lig", "cup"].contains(words[index + 2])
    }

    /// English for English-speaking countries, another language for the rest; nil for a mix or a country that
    /// broadcasts in both (India).
    static func ofCountries(_ countries: Set<String>) -> Int? {
        let judged = countries.filter { !mixedCountries.contains($0) }
        guard !judged.isEmpty else { return nil }
        let english = judged.filter { englishCountries.contains($0) }
        if english.count == judged.count { return Self.english }
        return english.isEmpty ? other : nil
    }

    /// A two- or three-letter code ("uk", "eng", "ar", "ger") as a language, through search's code table. `strict`
    /// is for a code that isn't where a name puts its country (in brackets, before "commentary"): there a two-letter
    /// code counts only from `bracketCodes`, as "No commentary", "TV feed" and "(SD)" are not Norway, Tuvalu, Sudan.
    static func ofCode(_ code: String, lexicon: GFSearchLexicon, strict: Bool = false) -> Int? {
        guard (2 ... 3).contains(code.utf8.count) else { return nil }
        if strict, code.utf8.count == 2, !bracketCodes.contains(code) { return nil }
        if let said = extraCodes[code] { return said }
        guard let concept = lexicon.codes[code] else { return nil }
        return ofCountries([String(concept.dropFirst())])
    }

    /// The countries of the flags in `text`: regional indicator pairs (🇬🇧 → "gb") and the UK nations' tag flags
    /// (🏴󠁧󠁢󠁥󠁮󠁧󠁿 → "gb").
    static func flagCountries(_ text: String) -> [String] {
        var found: [String] = []
        var pending: Character?
        var tags: String?
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if (0x1F1E6 ... 0x1F1FF).contains(value) {
                let letter = Character(Unicode.Scalar(value - 0x1F1E6 + 0x61)!)
                if let first = pending {
                    found.append(String([first, letter]))
                    pending = nil
                } else {
                    pending = letter
                }
                continue
            }
            pending = nil
            if value == 0x1F3F4 {
                tags = ""
            } else if (0xE0061 ... 0xE007A).contains(value), tags != nil {
                tags?.append(Character(Unicode.Scalar(value - 0xE0000)!))
            } else if value == 0xE007F, let spelled = tags {
                if spelled.hasPrefix("gb") { found.append("gb") }
                tags = nil
            } else {
                tags = nil
            }
        }
        return found
    }

    /// A code or a language alone in brackets: "(UK)", "[AR]", "(English)". "(HD)" or "(Backup)" say nothing.
    private static func ofBrackets(_ text: String, lexicon: GFSearchLexicon) -> Int? {
        var inside: String?
        for character in text {
            if character == "(" || character == "[" {
                inside = ""
            } else if character == ")" || character == "]" {
                if let segment = inside {
                    let words = GFSearchText.words(segment)
                    if words.count == 1 {
                        if let said = languageWords[words[0]] { return said }
                        if let said = ofCode(words[0], lexicon: lexicon, strict: true) { return said }
                    }
                }
                inside = nil
            } else {
                inside?.append(character)
            }
        }
        return nil
    }

    // MARK: - Word lists

    static let englishCountries: Set<String> = ["gb", "us", "ie", "au", "nz", "ca", "za", "jm"]
    static let mixedCountries: Set<String> = ["in"]

    /// The two-letter codes read in brackets or before "commentary": countries IPTV lists name that way, none of them
    /// a common English word or a picture tag.
    static let bracketCodes: Set<String> = [
        "uk", "gb", "us", "en", "ie", "au", "ca", "nz", "za", "de", "fr", "es", "it", "pt", "br", "pl", "nl", "tr",
        "ru", "ar", "gr", "ro", "hu", "cz", "se", "dk", "fi", "lv", "lt", "ee", "ua", "il", "mx", "rs", "hr", "bg", "sk",
        "si", "al", "ch", "jp", "kr", "cn"
    ]

    /// Codes IPTV lists use that search's country table reads otherwise or not at all.
    static let extraCodes: [String: Int] = ["ara": other, "arb": other]

    /// Words after a language that make it a competition's name, not the commentary's.
    static let competitionWords: Set<String> = [
        "league", "open", "cup", "championship", "championships", "grand", "gp", "masters", "football", "soccer",
        "basketball"
    ]

    /// Words a guide line puts after a language to mean the sound ("English commentary", "ENG audio").
    static let soundWords: Set<String> = [
        "commentary", "commentaries", "commentator", "commentators", "audio", "language", "feed", "version", "sound",
        "dub", "dubbed", "kommentar", "commentaire", "comentario", "commento", "kommentaator", "komentars"
    ]

    /// Language names, folded (`GFSearchText.fold`): English and its names in other languages, then the others.
    static let languageWords: [String: Int] = {
        var words: [String: Int] = [:]
        for word in [
            "english", "englisch", "anglais", "ingles", "inglese", "engels", "angielski", "anglu", "angliyskiy",
            "angliyska", "angliiskii"
        ] {
            words[word] = english
        }
        for word in [
            "arabic", "arab", "arabe", "french", "francais", "spanish", "espanol", "castellano", "latino", "german",
            "deutsch", "italian", "italiano", "portuguese", "portugues", "polish", "polski", "dutch", "nederlands",
            "turkish", "turkce", "russian", "russkiy", "greek", "hebrew", "hindi", "urdu", "tamil", "telugu", "bengali",
            "persian", "farsi", "kurdish", "albanian", "shqip", "romanian", "hungarian", "magyar", "czech", "cesky",
            "slovak", "swedish", "svenska", "norwegian", "norsk", "danish", "dansk", "finnish", "suomi", "latvian",
            "latviesu", "lithuanian", "estonian", "ukrainian", "serbian", "croatian", "hrvatski", "bosnian",
            "bulgarian", "slovenian", "macedonian", "chinese", "mandarin", "cantonese", "japanese", "korean", "thai",
            "vietnamese", "malay", "indonesian", "tagalog", "armenian", "georgian", "azerbaijani", "kazakh"
        ] {
            words[word] = other
        }
        return words
    }()
}

/// Whether a channel's name holds a broadcaster ESPN lists for the game.
nonisolated enum GFSportsBroadcast {
    /// True when `channelName` holds one of `broadcasters` as whole words in order ("NBC" in "US: NBC HD", "NBA TV" in
    /// "NBA TV Canada"; "NBC" not in "NBCSN").
    static func named(_ broadcasters: [String], in channelName: String) -> Bool {
        let name = GFSearchText.words(channelName)
        guard !name.isEmpty else { return false }
        for broadcaster in broadcasters {
            let words = GFSearchText.words(broadcaster)
            guard !words.isEmpty, words.joined().utf8.count >= 2, words.count <= name.count else { continue }
            for start in 0 ... (name.count - words.count) where Array(name[start ..< start + words.count]) == words {
                return true
            }
        }
        return false
    }
}
