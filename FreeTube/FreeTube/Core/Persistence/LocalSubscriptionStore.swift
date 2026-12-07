import Foundation
import Observation

struct LocalSubscription: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    var channelURL: URL?
    var thumbnailURL: URL?

    var channel: Channel {
        Channel(
            id: id,
            name: name,
            handle: nil,
            thumbnailURL: thumbnailURL,
            bannerURL: nil,
            subscriberCount: nil,
            videoCount: nil,
            isSubscribed: true,
            descriptionText: nil
        )
    }
}

enum LocalSubscriptionImportError: LocalizedError {
    case unreadableFile
    case invalidHeader
    case noChannels

    var errorDescription: String? {
        switch self {
        case .unreadableFile: return "The selected file could not be read as UTF-8 CSV."
        case .invalidHeader: return "The CSV must contain Channel Id, Channel Url, and Channel Title columns."
        case .noChannels: return "No valid channels were found in the CSV."
        }
    }
}

/// Device-only source of truth for subscriptions. It deliberately does not depend on account
/// account state: remote YouTube changes cannot alter the device-local list.
@available(iOS 17.0, *)
@Observable
nonisolated final class LocalSubscriptionStore {
    static let shared = LocalSubscriptionStore()

    nonisolated private static let defaultsKey = "com.leshko.freetube.localSubscriptions.v1"
    private let lock = NSRecursiveLock()
    private var storedSubscriptions: [LocalSubscription] = []

    var subscriptions: [LocalSubscription] {
        lock.withLock { storedSubscriptions }
    }

    private init() {
        storedSubscriptions = Self.readPersisted()
    }

    func contains(_ channelID: String) -> Bool {
        lock.withLock { storedSubscriptions.contains { $0.id == channelID } }
    }

    nonisolated static func containsPersisted(_ channelID: String) -> Bool {
        readPersisted().contains { $0.id == channelID }
    }

    func add(_ channel: Channel) {
        let item = LocalSubscription(
            id: channel.id,
            name: channel.name.isEmpty ? channel.id : channel.name,
            channelURL: URL(string: "https://www.youtube.com/channel/\(channel.id)"),
            thumbnailURL: channel.thumbnailURL
        )
        upsert(item)
    }

    func remove(channelID: String) {
        lock.withLock {
            let oldCount = storedSubscriptions.count
            storedSubscriptions.removeAll { $0.id == channelID }
            if storedSubscriptions.count != oldCount {
                LocalSubscriptionGroupStore.shared.removeChannel(channelID)
                persist()
            }
        }
    }

    func remove(at offsets: IndexSet) {
        lock.withLock {
            for index in offsets.sorted(by: >) where storedSubscriptions.indices.contains(index) {
                LocalSubscriptionGroupStore.shared.removeChannel(storedSubscriptions[index].id)
                storedSubscriptions.remove(at: index)
            }
            persist()
        }
    }

    func removeAll() {
        lock.withLock {
            storedSubscriptions.removeAll()
            LocalSubscriptionGroupStore.shared.replaceAll(
                with: LocalSubscriptionGroupStore.shared.groups,
                validChannelIDs: []
            )
            persist()
        }
    }

    func replaceAll(with restored: [LocalSubscription]) {
        lock.withLock {
            storedSubscriptions = restored
            sortAndPersist()
        }
    }

    /// Imports YouTube/Google Takeout's subscription CSV format. Existing channels are updated,
    /// not duplicated, and channels already saved manually remain in the list.
    @discardableResult
    func importCSV(data: Data) throws -> Int {
        guard var text = String(data: data, encoding: .utf8) else {
            throw LocalSubscriptionImportError.unreadableFile
        }
        if text.first == "\u{feff}" { text.removeFirst() }

        let rows = Self.parseCSV(text).filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
        guard let header = rows.first else { throw LocalSubscriptionImportError.invalidHeader }
        let normalized = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard let idIndex = normalized.firstIndex(of: "channel id"),
              let urlIndex = normalized.firstIndex(of: "channel url"),
              let titleIndex = normalized.firstIndex(of: "channel title") else {
            throw LocalSubscriptionImportError.invalidHeader
        }

        var imported = 0
        for row in rows.dropFirst() {
            guard row.indices.contains(idIndex), row.indices.contains(titleIndex) else { continue }
            let id = row[idIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { continue }
            let title = row[titleIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            let urlText = row.indices.contains(urlIndex)
                ? row[urlIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            upsert(LocalSubscription(
                id: id,
                name: title.isEmpty ? id : title,
                channelURL: URL(string: urlText),
                thumbnailURL: nil
            ), persistImmediately: false)
            imported += 1
        }
        guard imported > 0 else { throw LocalSubscriptionImportError.noChannels }
        sortAndPersist()
        return imported
    }

    /// Exports the same three-column CSV accepted by Import Subscriptions, including titles
    /// containing commas, quotes, or line breaks. The full JSON backup retains richer metadata.
    func exportCSV() -> Data {
        let header = "Channel Id,Channel Url,Channel Title\r\n"
        let rows = lock.withLock {
            storedSubscriptions.map { subscription in
                let url = subscription.channelURL?.absoluteString
                    ?? "https://www.youtube.com/channel/\(subscription.id)"
                return [subscription.id, url, subscription.name]
                    .map(Self.escapedCSVField)
                    .joined(separator: ",")
            }
        }
        return Data((header + rows.joined(separator: "\r\n") + (rows.isEmpty ? "" : "\r\n")).utf8)
    }

    nonisolated private static func escapedCSVField(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else {
            return value
        }
        return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private func upsert(_ item: LocalSubscription, persistImmediately: Bool = true) {
        lock.withLock {
            if let index = storedSubscriptions.firstIndex(where: { $0.id == item.id }) {
                var merged = item
                if merged.name == merged.id, storedSubscriptions[index].name != storedSubscriptions[index].id {
                    merged.name = storedSubscriptions[index].name
                }
                if merged.channelURL == nil { merged.channelURL = storedSubscriptions[index].channelURL }
                if merged.thumbnailURL == nil { merged.thumbnailURL = storedSubscriptions[index].thumbnailURL }
                storedSubscriptions[index] = merged
            } else {
                storedSubscriptions.append(item)
            }
            if persistImmediately { sortAndPersist() }
        }
    }

    private func sortAndPersist() {
        lock.withLock {
            storedSubscriptions.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            persist()
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(storedSubscriptions) else { return }
        UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }

    nonisolated private static func readPersisted() -> [LocalSubscription] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let values = try? JSONDecoder().decode([LocalSubscription].self, from: data) else {
            return []
        }
        return values
    }

    /// Small RFC 4180-style parser supporting quoted titles, embedded commas, escaped quotes,
    /// and both LF and CRLF line endings.
    nonisolated private static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var index = text.startIndex

        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if character == "\"" {
                if quoted, next < text.endIndex, text[next] == "\"" {
                    field.append("\"")
                    index = text.index(after: next)
                    continue
                }
                quoted.toggle()
            } else if character == ",", !quoted {
                row.append(field)
                field = ""
            } else if character == "\n", !quoted {
                row.append(field.trimmingCharacters(in: CharacterSet(charactersIn: "\r")))
                rows.append(row)
                row = []
                field = ""
            } else {
                field.append(character)
            }
            index = next
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field.trimmingCharacters(in: CharacterSet(charactersIn: "\r")))
            rows.append(row)
        }
        return rows
    }
}
