import Foundation

/// Saves and loads the profile library as JSON.
/// Default location: ~/Library/Application Support/Halcyon/profiles.json
/// (copied once from ~/Library/Application Support/MacFanControl/ after the rename).
public struct ProfileStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultStore() -> ProfileStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let store = ProfileStore(fileURL: base
            .appendingPathComponent("Halcyon", isDirectory: true)
            .appendingPathComponent("profiles.json"))
        store.adoptLegacyFile(base.appendingPathComponent("MacFanControl/profiles.json"))
        return store
    }

    /// The app used to be called MacFanControl. If there are no profiles under the new name
    /// yet, start from a copy of the old ones (the old file is left alone).
    public func adoptLegacyFile(_ legacy: URL) {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: fileURL.path), fm.fileExists(atPath: legacy.path) else { return }
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: legacy, to: fileURL)
    }

    /// Returns nil if there is no file yet. Throws if the file exists but can't be read.
    public func load() throws -> ProfileLibrary? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(ProfileLibrary.self, from: data)
    }

    public func save(_ library: ProfileLibrary) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(library)
        try data.write(to: fileURL, options: .atomic)
    }

    /// Writes a single profile to a standalone file (for sharing / backup).
    public static func export(_ profile: Profile, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(profile).write(to: url, options: .atomic)
    }

    /// Reads a profile exported with `export`. Gives it new IDs so it never clashes.
    public static func importProfile(from url: URL) throws -> Profile {
        let p = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: url))
        return p.duplicated(name: p.name)
    }
}
