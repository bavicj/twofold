import SwiftUI

/// The items picked for renaming together, and what else is in their folder.
struct BatchRenameRequest: Identifiable {
    let id = UUID()
    let folder: URL
    let items: [FileItem]
    /// Names in the folder that are not being renamed.
    let others: Set<String>
}

/// Renames several items by one rule, with a preview of every new name.
struct BatchRenameSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let request: BatchRenameRequest

    @State private var rule = BatchRename()

    private var oldNames: [String] { request.items.map(\.name) }

    private var newNames: [String] {
        request.items.enumerated().map { index, item in
            rule.name(for: item.name, index: index, isDirectory: item.isDirectory)
        }
    }

    var body: some View {
        let new = newNames
        // Servers tell "a.txt" and "A.txt" apart; this Mac's disks usually do not.
        let problem = BatchRename.problem(
            old: oldNames, new: new, others: request.others, caseSensitive: request.folder.isRemote
        )

        VStack(alignment: .leading, spacing: 0) {
            Text("Rename \(request.items.count) Items")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 12)

            Picker("Rule", selection: $rule.mode) {
                ForEach(BatchRename.Mode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)

            Form {
                switch rule.mode {
                case .replace:
                    TextField("Find", text: $rule.find)
                    TextField("Replace with", text: $rule.replacement)
                    Toggle("Ignore upper and lower case", isOn: $rule.ignoreCase)
                case .add:
                    TextField("Text", text: $rule.addition)
                    Picker("Where", selection: $rule.addAtEnd) {
                        Text("After the name").tag(true)
                        Text("Before the name").tag(false)
                    }
                case .number:
                    TextField("Name", text: $rule.base, prompt: Text("For example “Photo ”"))
                    Stepper("Start at \(rule.start)", value: $rule.start, in: 0...99_999)
                    Stepper("Digits: \(rule.digits)", value: $rule.digits, in: 1...6)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(height: 170)

            List(Array(zip(oldNames, new).enumerated()), id: \.offset) { _, pair in
                HStack(spacing: 8) {
                    Text(pair.0)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text(pair.1)
                        .fontWeight(pair.0 == pair.1 ? .regular : .medium)
                        .foregroundStyle(pair.0 == pair.1 ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(size: 12))
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))

            Divider()
            HStack(spacing: 12) {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 12)
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") {
                    dismiss()
                    app.rename(request.items, to: new, in: request.folder)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 560, height: 560)
    }
}
