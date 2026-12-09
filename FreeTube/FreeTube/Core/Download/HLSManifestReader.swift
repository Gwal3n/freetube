import Foundation

/// Reads a multivariant HLS manifest far enough to find the preferred audio rendition's media
/// playlist. Playback needs this for audio-only sessions; downloads use direct streams instead.
@available(iOS 17.0, *)
nonisolated final class HLSManifestReader: @unchecked Sendable {
    private let session: URLSession

    init(session: URLSession? = nil) {
        self.session = session ?? AnonymousURLSession.make { $0.urlCache = nil }
    }

    func preferredAudioPlaylistURL(from manifestURL: URL) async throws -> URL? {
        var request = URLRequest(url: manifestURL)
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8),
              text.hasPrefix("#EXTM3U") else {
            throw HLSManifestError.invalidPlaylist
        }
        return Self.preferred(from: Self.audioRenditions(in: text, baseURL: manifestURL))?.url
    }

    // MARK: - Parsing

    private struct AudioRendition {
        let url: URL
        let name: String
        let isDefault: Bool
        let isAutoSelect: Bool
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

    /// Dubbed tracks are never the original audio, so they sort last.
    private static func preferred(from renditions: [AudioRendition]) -> AudioRendition? {
        renditions.first { $0.isDefault && !$0.name.localizedCaseInsensitiveContains("dubbed") }
            ?? renditions.first { $0.isDefault }
            ?? renditions.first { $0.isAutoSelect && !$0.name.localizedCaseInsensitiveContains("dubbed") }
            ?? renditions.first { !$0.name.localizedCaseInsensitiveContains("dubbed") }
            ?? renditions.first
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

@available(iOS 17.0, *)
private enum HLSManifestError: Error {
    case invalidPlaylist
}
