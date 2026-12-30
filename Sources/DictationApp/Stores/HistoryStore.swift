import AppKit
import Combine
import DictationCore

struct HistoryEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let language: DictationLanguage?
    let text: String
}

/// Past transcripts, newest first, kept in
/// `~/Library/Application Support/Dictation/history.json`. Writes happen off the main thread.
@MainActor
final class HistoryStore: ObservableObject {
    static let capacity = 200

    @Published private(set) var entries: [HistoryEntry] = []

    private let fileURL: URL
    private let writeQueue = DispatchQueue(label: "dictation.history", qos: .utility)

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        fileURL = support.appendingPathComponent("Dictation/history.json")
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? Self.decoder.decode([HistoryEntry].self, from: data) {
            entries = Array(stored.prefix(Self.capacity))
        }
    }

    func add(text: String, language: DictationLanguage?) {
        entries.insert(HistoryEntry(id: UUID(), date: Date(), language: language, text: text), at: 0)
        if entries.count > Self.capacity {
            entries.removeLast(entries.count - Self.capacity)
        }
        save()
    }

    func clear() {
        entries.removeAll()
        save()
    }

    /// Waits for pending writes; called before the app quits.
    func flush() {
        writeQueue.sync {}
    }

    static func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func save() {
        let snapshot = entries
        let url = fileURL
        writeQueue.async {
            Self.write(snapshot, to: url)
        }
    }

    private nonisolated static func write(_ entries: [HistoryEntry], to url: URL) {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(entries).write(to: url, options: .atomic)
            // Dictated text is private: readable by the user only.
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            Log.app.error("Could not save history: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
