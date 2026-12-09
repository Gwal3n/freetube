import Foundation

/// Reads HLS manifests: the preferred audio rendition for playback, the rendition playlists a
/// download needs, and the segments a media playlist lists.
@available(iOS 17.0, *)
nonisolated final class HLSManifestReader: @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession? = nil) {
        self.session = session ?? AnonymousURLSession.make { $0.urlCache = nil }
    }

    func preferredAudioPlaylistURL(from manifestURL: URL) async throws -> URL? {
        let text = try await manifestText(at: manifestURL)
        return Self.preferred(from: Self.audioRenditions(in: text, baseURL: manifestURL))?.url
    }

    /// What a manifest lists: one media playlist, or a video variant and an optional audio rendition.
    enum Playlists: Sendable {
        case single(URL)
        case variants(video: URL, audio: URL?)
    }

    func playlists(inManifestAt manifestURL: URL, maxHeight: Int) async throws -> Playlists {
        let text = try await manifestText(at: manifestURL)
        guard let video = Self.preferredVariant(
            Self.videoVariants(in: text, baseURL: manifestURL),
            maxHeight: maxHeight
        ) else { return .single(manifestURL) }
        let audio = Self.preferred(from: Self.audioRenditions(in: text, baseURL: manifestURL))?.url
        return .variants(video: video.url, audio: audio)
    }

    func mediaPlaylist(at playlistURL: URL) async throws -> HLSMediaPlaylist {
        let text = try await manifestText(at: playlistURL)
        var initSegment: HLSSegment?
        var segments: [HLSSegment] = []
        var pendingBytes: ClosedRange<Int64>?
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXT-X-KEY:") {
                let attributes = Self.parseAttributes(String(line.dropFirst("#EXT-X-KEY:".count)))
                if let method = attributes["METHOD"], method != "NONE" {
                    throw HLSManifestError.encrypted
                }
            } else if line.hasPrefix("#EXT-X-MAP:") {
                let attributes = Self.parseAttributes(String(line.dropFirst("#EXT-X-MAP:".count)))
                if let uri = attributes["URI"], let url = Self.resolve(uri, relativeTo: playlistURL) {
                    initSegment = HLSSegment(url: url, bytes: Self.byteRange(attributes["BYTERANGE"]))
                }
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                pendingBytes = Self.byteRange(String(line.dropFirst("#EXT-X-BYTERANGE:".count)))
            } else if !line.isEmpty, !line.hasPrefix("#") {
                if let url = Self.resolve(line, relativeTo: playlistURL) {
                    segments.append(HLSSegment(url: url, bytes: pendingBytes))
                }
                pendingBytes = nil
            }
        }
        return HLSMediaPlaylist(initSegment: initSegment, segments: segments)
    }

    // MARK: - Fetching

    private func manifestText(at url: URL) async throws -> String {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8),
              text.hasPrefix("#EXTM3U") else {
            throw HLSManifestError.invalidPlaylist
        }
        return text
    }

    // MARK: - Parsing

    private struct AudioRendition {
        let url: URL
        let name: String
        let isDefault: Bool
        let isAutoSelect: Bool
    }

    private struct VideoVariant {
        let url: URL
        let height: Int
        let bandwidth: Int
    }

    private static func audioRenditions(in text: String, baseURL: URL) -> [AudioRendition] {
        var renditions: [AudioRendition] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#EXT-X-MEDIA:") else { continue }
            let attributes = parseAttributes(String(line.dropFirst("#EXT-X-MEDIA:".count)))
            guard attributes["TYPE"] == "AUDIO",
                  let uri = attributes["URI"],
                  let url = resolve(uri, relativeTo: baseURL) else { continue }
            renditions.append(AudioRendition(
                url: url,
                name: attributes["NAME"] ?? attributes["LANGUAGE"] ?? "Audio",
                isDefault: attributes["DEFAULT"] == "YES",
                isAutoSelect: attributes["AUTOSELECT"] == "YES"
            ))
        }
        return renditions
    }

    private static func videoVariants(in text: String, baseURL: URL) -> [VideoVariant] {
        var variants: [VideoVariant] = []
        var pending: (height: Int, bandwidth: Int)?
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                let attributes = parseAttributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
                let height = Int((attributes["RESOLUTION"] ?? "").split(separator: "x").last ?? "") ?? 0
                pending = (height, Int(attributes["BANDWIDTH"] ?? "") ?? 0)
            } else if !line.isEmpty, !line.hasPrefix("#"), let info = pending {
                if let url = resolve(line, relativeTo: baseURL) {
                    variants.append(VideoVariant(url: url, height: info.height, bandwidth: info.bandwidth))
                }
                pending = nil
            }
        }
        return variants
    }

    /// The tallest variant within `maxHeight`; the shortest when every variant is above it.
    private static func preferredVariant(_ variants: [VideoVariant], maxHeight: Int) -> VideoVariant? {
        let measured = variants.filter { $0.height > 0 }
        guard !measured.isEmpty else {
            return variants.max { $0.bandwidth < $1.bandwidth }
        }
        let withinLimit = measured.filter { $0.height <= maxHeight }
        if let tallest = withinLimit.max(by: { ($0.height, $0.bandwidth) < ($1.height, $1.bandwidth) }) {
            return tallest
        }
        return measured.min { $0.height < $1.height }
    }

    /// Dubbed tracks are never the original audio, so they sort last.
    private static func preferred(from renditions: [AudioRendition]) -> AudioRendition? {
        renditions.first { $0.isDefault && !$0.name.localizedCaseInsensitiveContains("dubbed") }
            ?? renditions.first { $0.isDefault }
            ?? renditions.first { $0.isAutoSelect && !$0.name.localizedCaseInsensitiveContains("dubbed") }
            ?? renditions.first { !$0.name.localizedCaseInsensitiveContains("dubbed") }
            ?? renditions.first
    }

    /// `length@offset` of a single-file playlist, as an inclusive byte range.
    private static func byteRange(_ value: String?) -> ClosedRange<Int64>? {
        guard let value, !value.isEmpty else { return nil }
        let pieces = value.split(separator: "@")
        guard let length = Int64(pieces[0]) else { return nil }
        let offset = pieces.count > 1 ? (Int64(pieces[1]) ?? 0) : 0
        return offset...(offset + length - 1)
    }

    private static func parseAttributes(_ input: String) -> [String: String] {
        var result: [String: String] = [:]
        var start = input.startIndex
        var inQuotes = false
        var pieces: [Substring] = []
        for index in input.indices {
            if input[index] == "\"" { inQuotes.toggle() }
            if input[index] == ",", !inQuotes {
                pieces.append(input[start..<index])
                start = input.index(after: index)
            }
        }
        pieces.append(input[start...])
        for piece in pieces {
            guard let equals = piece.firstIndex(of: "=") else { continue }
            let key = piece[..<equals].trimmingCharacters(in: .whitespaces)
            var value = piece[piece.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value.removeFirst()
                value.removeLast()
            }
            result[key] = value
        }
        return result
    }

    private static func resolve(_ value: String, relativeTo baseURL: URL) -> URL? {
        URL(string: value, relativeTo: baseURL)?.absoluteURL
    }
}

/// One resource of a media playlist: the init segment or a media segment. A single-file playlist
/// keeps them all inside one file and marks each with a byte range.
@available(iOS 17.0, *)
nonisolated struct HLSSegment: Sendable {
    let url: URL
    let bytes: ClosedRange<Int64>?
}

@available(iOS 17.0, *)
nonisolated struct HLSMediaPlaylist: Sendable {
    let initSegment: HLSSegment?
    let segments: [HLSSegment]
}

@available(iOS 17.0, *)
private enum HLSManifestError: Error {
    case invalidPlaylist
    case encrypted
}
