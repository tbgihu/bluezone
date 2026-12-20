import Foundation

/// Bluezone's only configuration: `config.json`, root-owned, written atomically by the controller alone. The window
/// changes it through the controller. Installing leaves the preset Off, so macOS keeps the fan until a preset is
/// chosen. It holds what the user chose and nothing else: the tuning is the code's (`Controller`).
///
/// Versions: until the first public release the schema is version 1 and changes in place, a new field always
/// optional with its default, and a field it doesn't know is ignored. After it, a change that can't be read that way gets a new version and a migration
/// step in `init(from:)`. A file from a newer version is refused, never overwritten: the controller then hands the
/// fan to macOS until a preset is chosen again.
public struct Config: Equatable, Sendable {
    public static let version = 1

    public var preset: Preset = .off
    /// The user's own curve: the curve of the preset they started editing from, as edited. `nil` until then.
    public var custom: Curve?
    public var updates = UpdateMode.automatic
    /// A macOS notification for each new sniffler finding.
    public var notify = true

    public init() {}

    /// The curve in effect; `nil` when macOS drives the fan.
    public var curve: Curve? { preset == .custom ? custom : preset.curve }

    /// Why the configuration can't be used, in words, or `nil` when it can.
    public var problem: String? {
        if preset == .custom && custom == nil { return "Custom is chosen but there is no custom curve." }
        return custom?.problem
    }

    public enum LoadError: Error, Equatable {
        /// Written by a newer Bluezone, of this version.
        case newer(Int)
        case invalid(String)
    }

    /// Reads and checks a configuration file's contents. A custom curve saved with points under the limit has them
    /// lifted onto it, as it runs.
    public static func load(_ data: Data) throws(LoadError) -> Config {
        var config: Config
        do {
            config = try JSONDecoder().decode(Config.self, from: data)
        } catch let error as LoadError {
            throw error
        } catch {
            throw .invalid("The configuration isn’t valid JSON of the expected shape.")
        }
        if let problem = config.problem { throw .invalid(problem) }
        config.custom = config.custom?.lifted
        return config
    }

    /// The file's contents, keys sorted so a change shows as itself.
    public func encoded() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try! encoder.encode(self)
    }
}

extension Config: Codable {
    enum CodingKeys: String, CodingKey {
        case version, preset, custom, updates, notify
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let version = try values.decode(Int.self, forKey: .version)
        if version > Self.version { throw LoadError.newer(version) }
        guard version >= 1 else { throw LoadError.invalid("The configuration has no valid version.") }
        let defaults = Config()
        preset = try values.decode(Preset.self, forKey: .preset)
        custom = try values.decodeIfPresent(Curve.self, forKey: .custom)
        updates = try values.decodeIfPresent(UpdateMode.self, forKey: .updates) ?? defaults.updates
        notify = try values.decodeIfPresent(Bool.self, forKey: .notify) ?? defaults.notify
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(Self.version, forKey: .version)
        try values.encode(preset, forKey: .preset)
        try values.encodeIfPresent(custom, forKey: .custom)
        try values.encode(updates, forKey: .updates)
        try values.encode(notify, forKey: .notify)
    }
}
