import Foundation
import Observation

/// Folder names the download surfaces offer. A folder is only a name in each file's metadata, so
/// this registry keeps one around while it is empty — and remembers the folder a download that is
/// still running will be filed in once it lands.
@available(iOS 17.0, *)
@Observable
@MainActor
final class DownloadFolderStore {
    static let shared = DownloadFolderStore()

    /// Every folder the user made, case-insensitively sorted.
    private(set) var folders: [String] = []

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var pending: [String: String]

    private nonisolated static let foldersKey = "downloadFolders"
    private nonisolated static let pendingKey = "downloadPendingFolders"

    private init() {
        folders = (defaults.stringArray(forKey: Self.foldersKey) ?? [])
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        pending = defaults.dictionary(forKey: Self.pendingKey) as? [String: String] ?? [:]
    }

    /// Every folder name: the ones made here and the ones a download still uses.
    var allFolders: [String] {
        Set(folders).union(DownloadsStore.shared.folders)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Adds a folder unless one already has that name, ignoring case (which gives back the
    /// existing spelling). Returns the name to file a download under, or nil for a blank one.
    func create(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = allFolders.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return existing
        }
        folders.append(trimmed)
        folders.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        persistFolders()
        return trimmed
    }

    /// Renames a folder and every download filed in it. Returns the name it ended up with, or
    /// nil when the new name is blank. A name another folder already has merges the two.
    func rename(_ folder: String, to newName: String) async -> String? {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let finalName = allFolders.first {
            $0 != folder && $0.caseInsensitiveCompare(trimmed) == .orderedSame
        } ?? trimmed
        folders.removeAll { $0 == folder }
        if !folders.contains(where: { $0.caseInsensitiveCompare(finalName) == .orderedSame }) {
            folders.append(finalName)
            folders.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        // A download picked this folder but hasn't landed yet — keep it pointing at the name.
        pending = pending.mapValues { $0 == folder ? finalName : $0 }
        defaults.set(pending, forKey: Self.pendingKey)
        persistFolders()
        await DownloadsStore.shared.moveAll(inFolder: folder, to: finalName)
        return finalName
    }

    /// Deletes a folder, leaving its downloads at the top level.
    func delete(_ folder: String) async {
        folders.removeAll { $0 == folder }
        // A download picked this folder but hasn't landed yet — send it to the top level.
        pending = pending.filter { $0.value != folder }
        defaults.set(pending, forKey: Self.pendingKey)
        persistFolders()
        await DownloadsStore.shared.moveAll(inFolder: folder, to: nil)
    }

    /// Folder picked in the download sheet for a download that hasn't finished yet.
    func pendingFolder(for videoID: String) -> String? {
        pending[videoID]
    }

    func setPendingFolder(_ folder: String?, for videoID: String) {
        pending[videoID] = folder
        defaults.set(pending, forKey: Self.pendingKey)
    }

    func clearPendingFolder(for videoID: String) {
        guard pending.removeValue(forKey: videoID) != nil else { return }
        defaults.set(pending, forKey: Self.pendingKey)
    }

    private func persistFolders() {
        defaults.set(folders, forKey: Self.foldersKey)
    }
}
