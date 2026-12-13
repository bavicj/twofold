import Foundation

/// A rule that gives several items new names at once.
struct BatchRename: Equatable {
    enum Mode: String, CaseIterable, Identifiable {
        case replace, add, number

        var id: String { rawValue }
        var title: String {
            switch self {
            case .replace: return "Replace Text"
            case .add: return "Add Text"
            case .number: return "Name and Number"
            }
        }
    }

    var mode: Mode = .replace

    // Replace Text
    var find = ""
    var replacement = ""
    var ignoreCase = true

    // Add Text
    var addition = ""
    /// After the name (before the extension) instead of in front of it.
    var addAtEnd = true

    // Name and Number
    var base = ""
    var start = 1
    var digits = 2

    /// The name the rule gives to the item at `index` (in list order). Folders have no extension.
    func name(for old: String, index: Int, isDirectory: Bool) -> String {
        let ext = isDirectory ? "" : (old as NSString).pathExtension
        let stem = ext.isEmpty ? old : (old as NSString).deletingPathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        switch mode {
        case .replace:
            guard !find.isEmpty else { return old }
            return old.replacingOccurrences(of: find, with: replacement, options: ignoreCase ? [.caseInsensitive] : [])
        case .add:
            return addAtEnd ? stem + addition + suffix : addition + old
        case .number:
            let number = String(start + index)
            let padded = String(repeating: "0", count: max(digits - number.count, 0)) + number
            return base + padded + suffix
        }
    }

    /// What stands in the way of a set of new names, in words; nil when they can be applied.
    /// `others` are the names in the folder that are not being renamed.
    static func problem(old: [String], new: [String], others: Set<String>, caseSensitive: Bool) -> String? {
        func key(_ name: String) -> String { caseSensitive ? name : name.lowercased() }
        if zip(old, new).allSatisfy({ $0 == $1 }) { return "No name would change." }
        var seen = Set<String>()
        let taken = Set(others.map(key))
        for name in new {
            if name.isEmpty { return "A name would be empty." }
            if name.contains("/") || name == "." || name == ".." { return "“\(name)” cannot be used as a name." }
            if !seen.insert(key(name)).inserted { return "Two items would both be named “\(name)”." }
            if taken.contains(key(name)) { return "“\(name)” already exists in this folder." }
        }
        return nil
    }

    /// The renames to carry out, in an order that works. When a new name is still held by
    /// another item of the set (a swap, or a shifted numbering), everything goes through
    /// temporary names first.
    static func steps(old: [String], new: [String], caseSensitive: Bool) -> [(from: String, to: String)] {
        func key(_ name: String) -> String { caseSensitive ? name : name.lowercased() }
        let changes = zip(old, new).filter { $0 != $1 }.map { (from: $0, to: $1) }
        let held = Set(changes.map { key($0.from) })
        // Also taken when only the case of a name changes ("a.txt" → "A.txt") on a disk that ignores case.
        guard changes.contains(where: { held.contains(key($0.to)) }) else { return changes }
        let tag = UUID().uuidString.prefix(8)
        let parked = changes.indices.map { ".twofold-rename-\(tag)-\($0)" }
        return zip(changes, parked).map { (from: $0.from, to: $1) }
            + zip(changes, parked).map { (from: $1, to: $0.to) }
    }
}
