import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        @Bindable var app = app
        let tab = app.activePane.tab
        let selectionCount = tab.selection.count
        let isRemote = tab.isRemote

        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 160, ideal: 200, max: 320)
        } detail: {
            PaneSplit()
                .padding(8)
                .background(Color(nsColor: .windowBackgroundColor))
                .overlay(alignment: .bottom) {
                    if !app.operations.isEmpty {
                        OperationsToast()
                            .padding(.bottom, 24)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.spring(duration: 0.3), value: app.operations.isEmpty)
                .navigationTitle(tab.title)
                .navigationSubtitle(tab.location)
                .sheet(item: $app.editingConnection) { connection in
                    ConnectionEditor(connection: connection)
                        .environment(app)
                }
                .sheet(item: $app.renaming) { request in
                    BatchRenameSheet(request: request)
                        .environment(app)
                }
                .sheet(item: $app.info) { request in
                    InfoSheet(request: request)
                        .environment(app)
                }
                .sheet(item: $app.comparison) { comparison in
                    CompareSheet(comparison: comparison)
                        .environment(app)
                }
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        toolbarButton("New Folder", "folder.badge.plus", help: "New Folder (F7)") {
                            app.newFolder()
                        }
                        toolbarButton("Copy", "doc.on.doc", help: "Copy to Other Pane (F5)") {
                            app.copyToOtherPane()
                        }
                        .disabled(selectionCount == 0)
                        toolbarButton("Move", "arrowshape.turn.up.right", help: "Move to Other Pane (F6)") {
                            app.moveToOtherPane()
                        }
                        .disabled(selectionCount == 0)
                        toolbarButton("Rename", "pencil", help: "Rename (F2)") {
                            app.renameSelection()
                        }
                        .disabled(selectionCount == 0)
                        toolbarButton(
                            isRemote ? "Delete" : "Trash",
                            "trash",
                            help: isRemote ? "Delete from the Server (F8 or ⌘⌫)" : "Move to Trash (F8 or ⌘⌫)"
                        ) {
                            app.trashSelection()
                        }
                        .disabled(selectionCount == 0)
                        toolbarButton("Quick Look", "eye", help: "Quick Look (Space)") {
                            NSApp.sendAction(#selector(PaneTableView.toggleQuickLook(_:)), to: nil, from: nil)
                        }
                        .disabled(selectionCount == 0 || isRemote)

                        Menu {
                            Toggle("Show Hidden Files", isOn: Binding(
                                get: { app.showHidden },
                                set: { _ in app.toggleHidden() }
                            ))
                            Button("Reload") { app.reloadAll() }
                            Button("Filter by Name") { app.showFilter() }
                            Divider()
                            Button("Show Same Folder in Other Pane") { app.openInOtherPane(tab.url) }
                            Button("Compare Folders…") { app.compareFolders() }
                            Button("Go to Folder…") { app.goToFolder() }
                            Divider()
                            Button("New Connection…") { app.newConnection() }
                        } label: {
                            Label("View Options", systemImage: "ellipsis.circle")
                        }
                        .help("View Options")
                    }
                }
        }
    }

    private func toolbarButton(_ title: String, _ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
        }
        .help(help)
    }
}

/// The two panes side by side with a draggable gap between them.
private struct PaneSplit: View {
    @AppStorage("splitFraction") private var fraction = 0.5
    @State private var isHoveringHandle = false

    private let handleWidth: CGFloat = 8
    private let minPaneWidth: CGFloat = 280

    var body: some View {
        GeometryReader { geometry in
            let available = max(geometry.size.width - handleWidth, 2 * minPaneWidth)
            let leftWidth = min(max(available * fraction, minPaneWidth), available - minPaneWidth)

            HStack(spacing: 0) {
                PaneView(side: .left)
                    .frame(width: leftWidth)
                Rectangle()
                    .fill(Color.clear)
                    .frame(width: handleWidth)
                    .overlay {
                        Capsule()
                            .fill(Color.primary.opacity(isHoveringHandle ? 0.25 : 0))
                            .frame(width: 3, height: 36)
                    }
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        isHoveringHandle = hovering
                        if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named("split"))
                            .onChanged { value in
                                fraction = min(max((value.location.x - handleWidth / 2) / available, 0.1), 0.9)
                            }
                    )
                    .onTapGesture(count: 2) { fraction = 0.5 }
                    .help("Drag to resize, double-click for equal panes")
                PaneView(side: .right)
                    .frame(maxWidth: .infinity)
            }
            .coordinateSpace(name: "split")
        }
        .frame(minWidth: 2 * minPaneWidth + handleWidth)
    }
}

/// Floating progress card for running copies and moves.
private struct OperationsToast: View {
    @Environment(AppState.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(app.operations) { operation in
                HStack(spacing: 12) {
                    Image(systemName: operation.symbol)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(operation.verb) “\(operation.currentName)”")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        ProgressView(value: operation.fraction)
                        Text(operation.detail)
                            .lineLimit(1)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Button {
                        operation.cancel()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(operation.isCancelled)
                    .help("Cancel")
                }
            }
        }
        .font(.callout)
        .padding(14)
        .frame(width: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1))
        }
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
    }
}
