import Foundation

public final class ConfigStore {
    public let paths: Paths

    public init(paths: Paths = Paths()) { self.paths = paths }

    /// Loads and validates config.json. A missing file is an empty configuration.
    public func load() throws -> Config {
        try SecureFS.ensurePrivateDir(paths.base)
        guard let data = try SecureFS.readPrivateFile(paths.config) else { return Config() }
        let config: Config
        do {
            config = try JSONDecoder().decode(Config.self, from: data)
        } catch {
            throw SwitchboardError("config.json could not be read (\(error.localizedDescription)). Fix or remove \(paths.config.path).")
        }
        try Validator.validate(config)
        return config
    }

    /// Load, change, validate, save, all under one lock. Nothing is written if validation fails.
    @discardableResult
    public func update(_ change: (inout Config) throws -> Void) throws -> Config {
        try SecureFS.ensurePrivateDir(paths.base)
        return try SecureFS.withExclusiveLock(paths.lock) {
            var config = try load()
            try change(&config)
            try Validator.validate(config)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try SecureFS.writePrivateFile(paths.config, try encoder.encode(config) + Data("\n".utf8))
            return config
        }
    }
}
