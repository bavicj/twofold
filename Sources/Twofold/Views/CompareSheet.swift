import Observation
import SwiftUI

/// One run of "Compare Folders": the two places, and what was found so far.
@MainActor @Observable
final class FolderComparison: Identifiable {
    enum Phase: Equatable {
        case reading(String)
        case failed(String)
        case ready
    }

    let id = UUID()
    let left: URL
    let right: URL
    var phase: Phase = .reading("")
    var items: [ComparedItem] = []
    var direction: SyncDirection = .toRight
    let token = CancelToken()

    init(left: URL, right: URL) {
        self.left = left
        self.right = right
    }

    var involvesServer: Bool { left.isRemote || right.isRemote }

    /// The items the chosen direction copies, each with its way: true is left → right.
    var steps: [(item: ComparedItem, toRight: Bool)] {
        items.compactMap { item in
            FolderCompare.copiesToRight(item, direction: direction).map { (item, $0) }
        }
    }

    static func describe(_ place: URL) -> String {
        place.isRemote ? "\(Remotes.shared.name(for: place.connectionID)): \(place.remotePath)" : place.path
    }
}

/// Lists what differs between the folders of the two panes and offers to copy the differences across.
struct CompareSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Bindable var comparison: FolderComparison

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Compare Folders")
                    .font(.title3.weight(.semibold))
                place("Left", comparison.left)
                place("Right", comparison.right)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            Group {
                switch comparison.phase {
                case .reading(let folder):
                    VStack(spacing: 10) {
                        ProgressView()
                        Text(folder.isEmpty ? "Reading both folders…" : "Reading “\(folder)”…")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                case .failed(let message):
                    ContentUnavailableView {
                        Label("The folders could not be compared", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    }
                case .ready where comparison.items.isEmpty:
                    ContentUnavailableView {
                        Label("No differences", systemImage: "checkmark.circle")
                    } description: {
                        Text("Both folders hold the same files.")
                    }
                case .ready:
                    differences
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footer
        }
        .frame(width: 720, height: 540)
    }

    private func place(_ label: String, _ url: URL) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            Image(systemName: url.isRemote ? "network" : "folder")
                .foregroundStyle(Color.accentColor)
            Text(FolderComparison.describe(url))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .font(.callout)
    }

    private var differences: some View {
        VStack(spacing: 0) {
            Picker("Copy", selection: $comparison.direction) {
                Text("Left → Right").tag(SyncDirection.toRight)
                Text("Right → Left").tag(SyncDirection.toLeft)
                Text("Both Ways").tag(SyncDirection.bothWays)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 360)
            .padding(.vertical, 10)

            List(comparison.items) { item in
                CompareRow(item: item, toRight: FolderCompare.copiesToRight(item, direction: comparison.direction))
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private var footer: some View {
        let count = comparison.steps.count
        return HStack(alignment: .center, spacing: 12) {
            if comparison.phase == .ready, !comparison.items.isEmpty {
                Text(note(count: count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(comparison.phase == .ready && !comparison.items.isEmpty ? "Cancel" : "Close") {
                comparison.token.cancel()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            if comparison.phase == .ready, !comparison.items.isEmpty {
                Button(count == 1 ? "Copy 1 Item" : "Copy \(count) Items") {
                    let steps = comparison.steps
                    dismiss()
                    app.copyDifferences(steps, left: comparison.left, right: comparison.right)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(count == 0)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func note(count: Int) -> String {
        var text = "Nothing is deleted, and a newer file is never replaced by an older one. "
            + "A replaced file goes to the Trash on this Mac; on a server it is overwritten."
        if comparison.involvesServer {
            text += " With a server, files count as changed when their sizes differ."
        }
        return text
    }
}

private struct CompareRow: View {
    let item: ComparedItem
    /// The way this item is copied; nil when it is left alone.
    let toRight: Bool?

    private var what: String {
        switch item.difference {
        case .onlyLeft: return "Only on the left"
        case .onlyRight: return "Only on the right"
        case .leftNewer: return "Newer on the left"
        case .rightNewer: return "Newer on the right"
        case .differs: return "Different"
        case .mismatch: return "A file on one side, a folder on the other"
        }
    }

    private var sizes: String {
        guard !item.isDirectory else { return "" }
        let left = item.leftSize.map(ProgressText.bytes) ?? "–"
        let right = item.rightSize.map(ProgressText.bytes) ?? "–"
        return "\(left)  |  \(right)"
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.isDirectory ? "folder" : "doc")
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(item.path)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(sizes)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.tertiary)
            Text(what)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 150, alignment: .trailing)
            Group {
                if let toRight {
                    Image(systemName: toRight ? "arrow.right.circle.fill" : "arrow.left.circle.fill")
                        .foregroundStyle(toRight ? Color.accentColor : Color.green)
                        .help(toRight ? "Will be copied to the right" : "Will be copied to the left")
                } else {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(.quaternary)
                        .help("Left as it is")
                }
            }
            .font(.system(size: 15))
            .frame(width: 22)
        }
        .padding(.vertical, 2)
        .opacity(toRight == nil ? 0.55 : 1)
    }
}
