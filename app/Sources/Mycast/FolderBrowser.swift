import AppKit
import Foundation
import ImageIO

struct FolderChildItem: Identifiable, Equatable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let sizeText: String
    let modifiedText: String

    var id: String { url.path }
}

enum FilePreviewContent: Equatable {
    case folder([FolderChildItem])
    case image(path: String, sizeText: String, modifiedText: String)
    case text(snippet: String, sizeText: String, modifiedText: String)
    case generic(name: String, path: String, sizeText: String, modifiedText: String)
}

/// Fast Finder-style directory inspector & file previewer with lightweight caching.
enum FolderBrowser {
    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "yaml", "yml", "toml", "xml", "html", "css", "js", "ts",
        "tsx", "jsx", "swift", "rs", "py", "rb", "go", "c", "h", "cpp", "hpp", "java", "kt",
        "sh", "zsh", "bash", "sql", "csv", "log", "env", "ini", "conf", "plist", "gitignore"
    ]

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "gif", "bmp", "tiff", "tif"
    ]

    private static let dateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    static func listContents(of path: String, limit: Int = 250) -> [FolderChildItem] {
        let dirURL = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey, .isHiddenKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var items: [FolderChildItem] = []
        items.reserveCapacity(min(urls.count, limit))

        for url in urls {
            let vals = try? url.resourceValues(forKeys: Set(keys))
            let isPackage = vals?.isPackage ?? false
            let isDir = (vals?.isDirectory ?? false) && !isPackage
            let size = vals?.fileSize ?? 0
            let mod = vals?.contentModificationDate.map { dateFormatter.localizedString(for: $0, relativeTo: Date()) } ?? ""

            items.append(FolderChildItem(
                url: url,
                name: url.lastPathComponent,
                isDirectory: isDir,
                sizeText: isDir ? "" : formatBytes(size),
                modifiedText: mod
            ))
        }

        // Folders first, then files alphabetically (case-insensitive)
        items.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        if items.count > limit {
            return Array(items.prefix(limit))
        }
        return items
    }

    static func preview(for item: FolderChildItem) -> FilePreviewContent {
        if item.isDirectory {
            return .folder(listContents(of: item.url.path, limit: 150))
        }
        let ext = item.url.pathExtension.lowercased()
        if imageExtensions.contains(ext) {
            return .image(path: item.url.path, sizeText: item.sizeText, modifiedText: item.modifiedText)
        }
        if textExtensions.contains(ext),
           let handle = try? FileHandle(forReadingFrom: item.url) {
            defer { try? handle.close() }
            let data = (try? handle.read(upToCount: 4096)) ?? Data()
            if let str = String(data: data, encoding: .utf8), !str.isEmpty {
                return .text(snippet: str, sizeText: item.sizeText, modifiedText: item.modifiedText)
            }
        }
        return .generic(name: item.name, path: displayPath(item.url.path), sizeText: item.sizeText, modifiedText: item.modifiedText)
    }

    static func displayPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    private static func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.0f KB", kb) }
        let mb = kb / 1024.0
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024.0)
    }
}
