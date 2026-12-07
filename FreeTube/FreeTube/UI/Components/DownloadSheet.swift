import Foundation

/// A sheet a downloaded file opens: the system share sheet, or the Files export picker.
enum DownloadSheet: Identifiable {
    case share(URL)
    case export(URL)

    var id: String {
        switch self {
        case .share(let url): return "share-\(url.absoluteString)"
        case .export(let url): return "export-\(url.absoluteString)"
        }
    }
}
