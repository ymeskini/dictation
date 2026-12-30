import SwiftUI

struct HistorySettingsView: View {
    @ObservedObject var history: HistoryStore
    let keepsHistory: Bool
    @State private var isConfirmingClear = false

    var body: some View {
        VStack(spacing: 0) {
            if history.entries.isEmpty {
                emptyState
            } else {
                List(history.entries) { entry in
                    HistoryRow(entry: entry)
                }
            }
            Divider()
            HStack {
                Text(summary)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Clear History…") { isConfirmingClear = true }
                    .disabled(history.entries.isEmpty)
            }
            .padding(12)
        }
        .confirmationDialog("Delete all \(history.entries.count) transcripts?", isPresented: $isConfirmingClear) {
            Button("Delete All", role: .destructive) { history.clear() }
        } message: {
            Text("This cannot be undone.")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Text(keepsHistory ? "No transcripts yet" : "History is turned off")
                .font(.headline)
            Text(keepsHistory ? "What you dictate will be listed here." : "Turn it on in General to keep what you dictate.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var summary: String {
        let count = history.entries.count
        let stored = count == 1 ? "1 transcript" : "\(count) transcripts"
        return "\(stored), stored only on this Mac (the newest \(HistoryStore.capacity) are kept)"
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                    if let language = entry.language {
                        Text(language.badge)
                            .padding(.horizontal, 5)
                            .background(.quaternary, in: Capsule())
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                Text(entry.text)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .multilineTextAlignment(entry.language?.isRightToLeft == true ? .trailing : .leading)
                    .frame(maxWidth: .infinity, alignment: entry.language?.isRightToLeft == true ? .trailing : .leading)
            }
            Button {
                HistoryStore.copyToClipboard(entry.text)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy this transcript")
        }
        .padding(.vertical, 4)
    }
}
