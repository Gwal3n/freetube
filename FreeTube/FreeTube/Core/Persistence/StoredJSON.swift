import Foundation

/// Reads a JSON blob from `UserDefaults` without letting a failed decode destroy it: a blob the
/// current model cannot read is copied to `<key>.unreadable` before the caller can overwrite the
/// original with a fresh, empty value.
nonisolated enum StoredJSON {
    static func load<T: Decodable>(
        _ type: T.Type,
        key: String,
        defaults: UserDefaults = .standard
    ) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        if let value = try? JSONDecoder().decode(T.self, from: data) { return value }
        defaults.set(data, forKey: quarantineKey(for: key))
        return nil
    }

    /// Same, for stores that keep the JSON as a `String`.
    static func load<T: Decodable>(
        _ type: T.Type,
        textKey key: String,
        defaults: UserDefaults = .standard
    ) -> T? {
        guard let text = defaults.string(forKey: key) else { return nil }
        guard let data = text.data(using: .utf8) else { return nil }
        if let value = try? JSONDecoder().decode(T.self, from: data) { return value }
        defaults.set(text, forKey: quarantineKey(for: key))
        return nil
    }

    static func quarantineKey(for key: String) -> String {
        key + ".unreadable"
    }
}
