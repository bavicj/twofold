import Foundation

enum SortKey: String {
    case name, size, modified, kind
}

/// One row in a pane: a file or folder with the attributes the list shows.
struct FileItem: Identifiable, Hashable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let isHidden: Bool
    let size: Int64?
    let modified: Date?
    let kind: String

    var id: URL { url }

    /// A folder the pane can navigate into (app bundles and other packages open like files).
    var isBrowsable: Bool { isDirectory && !isPackage }
}

extension FileItem {
    static let resourceKeys: [URLResourceKey] = [
        .nameKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isHiddenKey,
        .fileSizeKey, .contentModificationDateKey, .localizedTypeDescriptionKey,
    ]

    init(url: URL) {
        let values = try? url.resourceValues(forKeys: Set(Self.resourceKeys))
        var isDirectory = values?.isDirectory ?? false
        if values?.isSymbolicLink == true {
            // A link to a folder should behave like a folder.
            let target = url.resolvingSymlinksInPath()
            isDirectory = (try? target.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        }
        self.init(
            url: url,
            name: values?.name ?? url.lastPathComponent,
            isDirectory: isDirectory,
            isPackage: values?.isPackage ?? false,
            isHidden: values?.isHidden ?? false,
            size: isDirectory ? nil : values?.fileSize.map(Int64.init),
            modified: values?.contentModificationDate,
            kind: values?.localizedTypeDescription ?? ""
        )
    }

    /// Folders first, then by the chosen column; ties fall back to the name.
    static func sorted(_ items: [FileItem], by key: SortKey, ascending: Bool) -> [FileItem] {
        items.sorted { a, b in
            if a.isBrowsable != b.isBrowsable { return a.isBrowsable }
            let order: ComparisonResult
            switch key {
            case .name:
                order = a.name.localizedStandardCompare(b.name)
            case .size:
                order = compare(a.size ?? -1, b.size ?? -1)
            case .modified:
                order = compare(a.modified ?? .distantPast, b.modified ?? .distantPast)
            case .kind:
                order = a.kind.localizedStandardCompare(b.kind)
            }
            if order == .orderedSame {
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    private static func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }
}
