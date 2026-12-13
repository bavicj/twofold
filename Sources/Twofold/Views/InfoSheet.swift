import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The items whose details the Info sheet shows.
struct InfoRequest: Identifiable {
    let id = UUID()
    let items: [FileItem]
}

/// What the Info sheet tells about the selected items, gathered off the main thread.
struct InfoSummary: Sendable {
    /// The different permissions among the items, the first item's first. Empty when not known.
    var modes: [Int] = []
    var owners: [String] = []
    var groups: [String] = []
    var created: Date?

    /// Reads what a listing does not carry. Quick: sizes of folders are worked out separately.
    static func gather(_ items: [FileItem]) -> InfoSummary {
        var summary = InfoSummary()
        func add(_ value: String?, to list: inout [String]) {
            if let value, !value.isEmpty, !list.contains(value) { list.append(value) }
        }
        for item in items {
            var mode = item.permissions
            var owner = item.owner
            var group = item.group
            if !item.url.isRemote, let attributes = try? FileManager.default.attributesOfItem(atPath: item.url.path) {
                mode = (attributes[.posixPermissions] as? NSNumber)?.intValue
                owner = attributes[.ownerAccountName] as? String
                group = attributes[.groupOwnerAccountName] as? String
                if items.count == 1 { summary.created = attributes[.creationDate] as? Date }
            }
            if let mode, !summary.modes.contains(mode & 0o7777) { summary.modes.append(mode & 0o7777) }
            add(owner, to: &summary.owners)
            add(group, to: &summary.groups)
        }
        return summary
    }

    /// The size of everything selected. Nil when a folder on a server is among it:
    /// a server would have to be asked about every folder inside.
    static func size(of items: [FileItem]) -> Int64? {
        var total: Int64 = 0
        for item in items {
            if item.url.isRemote {
                guard !item.isDirectory, let size = item.size else { return nil }
                total += size
            } else {
                total += SizeProbe.size(of: item.url)
            }
        }
        return total
    }
}

/// Details of the selected items, with their permissions to look at and change (⌘I).
struct InfoSheet: View {
    @Environment(AppState.self) private var app
    let request: InfoRequest

    @State private var summary: InfoSummary?
    @State private var size: Int64?
    @State private var isSizing = true
    @State private var mode = 0
    @State private var original: Int?
    @State private var octal = ""
    @State private var recursive = false

    private var items: [FileItem] { request.items }
    private var single: FileItem? { items.count == 1 ? items[0] : nil }
    private var isRemote: Bool { items[0].url.isRemote }
    private var hasFolder: Bool { items.contains { $0.isDirectory } }
    private var isMixed: Bool { (summary?.modes.count ?? 0) > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            facts
            Divider()
            permissions
            Divider()
            HStack {
                Spacer()
                Button("Close") { app.info = nil }
                    .keyboardShortcut(.cancelAction)
                Button(items.count == 1 ? "Apply" : "Apply to \(items.count) Items") {
                    app.setPermissions(mode, of: items, recursive: recursive)
                    app.info = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canApply)
            }
        }
        .padding(20)
        .frame(width: 440)
        .task {
            let items = self.items
            let gathered = await Task.detached { InfoSummary.gather(items) }.value
            summary = gathered
            original = gathered.modes.first
            mode = gathered.modes.first ?? (hasFolder ? 0o755 : 0o644)
            octal = Permissions.octal(mode)
            size = await Task.detached { InfoSummary.size(of: items) }.value
            isSizing = false
        }
    }

    /// Something has to differ from what the items have now.
    private var canApply: Bool {
        guard summary != nil, Permissions.parseOctal(octal) == mode else { return false }
        return original == nil || mode != original || isMixed || recursive
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(single?.name ?? "\(items.count) items")
                    .font(.headline)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var icon: NSImage {
        guard let single else { return NSImage(named: NSImage.multipleDocumentsName) ?? NSWorkspace.shared.icon(for: .item) }
        if !single.url.isRemote { return NSWorkspace.shared.icon(forFile: single.url.path) }
        return NSWorkspace.shared.icon(for: single.isDirectory ? .folder : FileItem.type(forName: single.name))
    }

    private var subtitle: String {
        if let single { return single.kind.isEmpty ? (single.isDirectory ? "Folder" : "Document") : single.kind }
        let folders = items.filter(\.isDirectory).count
        let files = items.count - folders
        return [
            folders > 0 ? "\(folders) folder\(folders == 1 ? "" : "s")" : nil,
            files > 0 ? "\(files) file\(files == 1 ? "" : "s")" : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }

    private var facts: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            row("Size", sizeText)
            row("Where", whereText)
            if let single {
                if let modified = single.modified { row("Modified", Self.dateText(modified)) }
                if let created = summary?.created { row("Created", Self.dateText(created)) }
            }
            row("Owner", Self.list(summary?.owners))
            row("Group", Self.list(summary?.groups))
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            Text(value)
                .textSelection(.enabled)
                .lineLimit(3)
                .truncationMode(.middle)
        }
        .font(.callout)
    }

    private var sizeText: String {
        if isSizing { return "Calculating…" }
        guard let size else { return "Not known for folders on a server" }
        return "\(ProgressText.bytes(size)) (\(size.formatted()) bytes)"
    }

    private var whereText: String {
        let folder = items[0].url.parentLocation
        guard let id = folder.connectionID else { return folder.path }
        return "\(Remotes.shared.name(for: id)): \(folder.remotePath)"
    }

    private static func list(_ values: [String]?) -> String {
        guard let values else { return "…" }
        if values.isEmpty { return "Not shown by this server" }
        return values.count == 1 ? values[0] : "Different (\(values.prefix(3).joined(separator: ", "))\(values.count > 3 ? ", …" : ""))"
    }

    private static func dateText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Permissions")
                .font(.headline)
            Grid(alignment: .center, horizontalSpacing: 22, verticalSpacing: 8) {
                GridRow {
                    Text("")
                    ForEach(["Read", "Write", "Execute"], id: \.self) { title in
                        Text(title).font(.callout).foregroundStyle(.secondary)
                    }
                }
                ForEach(Array(["Owner", "Group", "Everyone else"].enumerated()), id: \.offset) { index, who in
                    GridRow {
                        Text(who)
                            .font(.callout)
                            .gridColumnAlignment(.leading)
                        ForEach(Permissions.bits[index], id: \.self) { bit in
                            Toggle(who, isOn: Binding(
                                get: { mode & bit != 0 },
                                set: { mode = $0 ? mode | bit : mode & ~bit }
                            ))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                        }
                    }
                }
            }
            HStack(spacing: 10) {
                Text("As a number")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                TextField("755", text: $octal)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .frame(width: 64)
                Text(Permissions.text(mode))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            if hasFolder {
                Toggle(items.count == 1 ? "Also apply to everything inside" : "Also apply to everything inside the folders", isOn: $recursive)
                    .font(.callout)
            }
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(summary == nil)
        // The boxes and the number are two views of one value.
        .onChange(of: octal) {
            if let typed = Permissions.parseOctal(octal), typed != mode { mode = typed }
        }
        .onChange(of: mode) {
            if Permissions.parseOctal(octal) != mode { octal = Permissions.octal(mode) }
        }
    }

    private var note: String? {
        var lines: [String] = []
        if let summary {
            if summary.modes.isEmpty {
                lines.append("This server does not show permissions. Choose them and press Apply to set them.")
            } else if isMixed {
                lines.append("The selected items have different permissions. Shown are those of “\(items[0].name)”; Apply gives them to all.")
            }
        }
        if recursive {
            lines.append("Folders inside get the same permissions. Files get them without Execute, unless a file can already be run.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
