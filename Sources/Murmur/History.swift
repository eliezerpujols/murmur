import AppKit


struct HistoryEntry: Codable, Identifiable, Hashable {
    let id: UUID
    let date: Date
    let text: String
}

/// Dictations from the last 7 days, saved to ~/Library/Application Support/Murmur/history.json.
@MainActor
final class HistoryStore: ObservableObject {
    static let retention: TimeInterval = 7 * 24 * 60 * 60

    @Published private(set) var entries: [HistoryEntry] = []
    private let url: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Murmur", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("history.json")
        if let data = try? Data(contentsOf: url),
           let saved = try? Self.decoder.decode([HistoryEntry].self, from: data) {
            entries = saved
        }
        prune()
    }

    func add(_ text: String) {
        entries.insert(HistoryEntry(id: UUID(), date: Date(), text: text), at: 0)
        prune()
        save()
    }

    func delete(_ entry: HistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    func clear() {
        entries.removeAll()
        save()
    }

    func prune() {
        let cutoff = Date().addingTimeInterval(-Self.retention)
        let before = entries.count
        entries.removeAll { $0.date < cutoff }
        if entries.count != before { save() }
    }

    private func save() {
        guard let data = try? Self.encoder.encode(entries) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .prettyPrinted; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()
}
