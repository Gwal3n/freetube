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
        quarantine(data, stored: data, key: key, defaults: defaults)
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
        quarantine(data, stored: text, key: key, defaults: defaults)
        return nil
    }

    static func quarantineKey(for key: String) -> String {
        key + ".unreadable"
    }

    /// Keeps the newest unreadable blob under `<key>.unreadable`. Loads repeat on every launch, so
    /// the same bytes are not copied again; different bytes move the older copy to a dated key.
    private static func quarantine(_ data: Data, stored: Any, key: String, defaults: UserDefaults) {
        let slot = quarantineKey(for: key)
        if let existing = defaults.object(forKey: slot) {
            if bytes(of: existing) == data { return }
            defaults.set(existing, forKey: "\(slot)-\(Int(Date().timeIntervalSince1970))")
        }
        defaults.set(stored, forKey: slot)
    }

    private static func bytes(of stored: Any) -> Data? {
        if let data = stored as? Data { return data }
        if let text = stored as? String { return Data(text.utf8) }
        return nil
    }
}
