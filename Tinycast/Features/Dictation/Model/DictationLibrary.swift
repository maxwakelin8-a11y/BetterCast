import Foundation

/// Everything a person sets up for dictation beyond its plain switches.
struct DictationLibrary: Codable, Equatable, Sendable {
    var profiles: [DictationProfile]
    var activeProfileID: UUID
    var vocabulary: [DictationVocabularyEntry] = []
    var options = DictationOptions()
    /// Fixed, since both processes start from an unsaved library and must mean the same mode.
    private static let firstProfileID = UUID(uuidString: "D1C7A710-0000-4000-8000-000000000001")!

    init() {
        var profile = DictationProfile(name: String(localized: "Default"), preset: .message)
        profile.id = Self.firstProfileID
        profiles = [profile]
        activeProfileID = profile.id
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decoded: [DictationProfile] = values.tolerantList(.profiles)
        guard let first = decoded.first else {
            throw DecodingError.dataCorruptedError(
                forKey: .profiles, in: values, debugDescription: "No mode could be read")
        }
        profiles = decoded
        let active: UUID = values.tolerant(.activeProfileID, first.id)
        activeProfileID = decoded.contains { $0.id == active } ? active : first.id
        vocabulary = values.tolerantList(.vocabulary)
        options = values.tolerant(.options, DictationOptions())
    }

    var activeProfile: DictationProfile {
        profiles.first { $0.id == activeProfileID } ?? profiles[0]
    }

    func profile(id: UUID) -> DictationProfile? {
        profiles.first { $0.id == id }
    }

    /// By ID, or by name as a deep link or the command line writes it.
    func profile(key: String) -> DictationProfile? {
        if let id = UUID(uuidString: key), let match = profile(id: id) { return match }
        return profiles.first { $0.title.caseInsensitiveCompare(key) == .orderedSame }
    }

    /// The mode for where the text is going: a site beats an app, and an app beats a category.
    func profile(bundleID: String?, address: String?) -> DictationProfile {
        guard options.switchesModeByApp else { return activeProfile }
        if let address,
            let match = profiles.first(where: {
                $0.sites.contains { DictationSite.matches($0, host: address) }
            })
        {
            return match
        }
        if let bundleID,
            let match = profiles.first(where: {
                $0.applications.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
            })
        {
            return match
        }
        // A web app is its site's kind first, and a browser only when nothing claims the site.
        let specific = DictationAppCategory.allCases.filter { $0 != .browsers }
        for categories in [specific, [.browsers]] {
            let matching = Set(categories.filter { $0.matches(bundleID: bundleID, host: address) })
            if let match = profiles.first(where: { !matching.isDisjoint(with: $0.categories) }) {
                return match
            }
        }
        return activeProfile
    }

    func profile(after id: UUID, offset: Int = 1) -> DictationProfile {
        let index = profiles.firstIndex { $0.id == id } ?? 0
        let count = profiles.count
        return profiles[((index + offset) % count + count) % count]
    }

    mutating func update(_ profile: DictationProfile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index] = profile
    }

    /// Adds or replaces a mode, which takes over any app, kind or site another mode had.
    mutating func save(_ profile: DictationProfile) {
        for index in profiles.indices where profiles[index].id != profile.id {
            profiles[index].applications.removeAll { profile.applications.contains($0) }
            profiles[index].categories.removeAll { profile.categories.contains($0) }
            profiles[index].sites.removeAll { profile.sites.contains($0) }
        }
        if self.profile(id: profile.id) == nil { profiles.append(profile) } else { update(profile) }
    }

    mutating func duplicate(_ id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles.insert(profiles[index].duplicate(), at: index + 1)
    }

    mutating func move(_ id: UUID, by offset: Int) {
        guard let index = profiles.firstIndex(where: { $0.id == id }),
            profiles.indices.contains(index + offset)
        else { return }
        profiles.swapAt(index, index + offset)
    }

    /// The last mode stays, since dictation always needs one.
    mutating func remove(_ id: UUID) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = profiles[0].id }
    }
}
