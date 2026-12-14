import AppKit
import SwiftUI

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

// MARK: - Popover

struct HistoryView: View {
    @ObservedObject var store: HistoryStore
    @ObservedObject var shortcuts: ShortcutSettings
    var onSettings: () -> Void

    @State private var query = ""
    @State private var copiedID: UUID?

    private struct DayGroup: Identifiable {
        let day: Date
        let entries: [HistoryEntry]
        var id: Date { day }
    }

    private var groups: [DayGroup] {
        let calendar = Calendar.current
        let matches = query.isEmpty ? store.entries
            : store.entries.filter { $0.text.localizedCaseInsensitiveContains(query) }
        let grouped = Dictionary(grouping: matches) { calendar.startOfDay(for: $0.date) }
        return grouped.keys.sorted(by: >).map { DayGroup(day: $0, entries: grouped[$0]!) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("History").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("Last 7 days").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06)))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)

            Divider()

            if groups.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                        ForEach(groups) { group in
                            Section {
                                ForEach(group.entries) { entry in
                                    HistoryRow(entry: entry, copied: copiedID == entry.id,
                                               onCopy: { copy(entry) }, onDelete: { store.delete(entry) })
                                }
                            } header: {
                                Text(dayTitle(group.day))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 14)
                                    .padding(.top, 8)
                                    .padding(.bottom, 4)
                                    .background(.regularMaterial)
                            }
                        }
                    }
                    .padding(.bottom, 6)
                }
            }

            Divider()

            HStack {
                Button("Clear All") { store.clear() }
                    .disabled(store.entries.isEmpty)
                Spacer()
                Button(action: onSettings) { Image(systemName: "gearshape") }
                    .help("Settings")
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(width: 360, height: 460)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "waveform").font(.system(size: 26)).foregroundStyle(.tertiary)
            Text(query.isEmpty ? "Nothing yet" : "No matches").font(.system(size: 13, weight: .medium))
            if query.isEmpty {
                Text(shortcuts.hint).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func copy(_ entry: HistoryEntry) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
        copiedID = entry.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if copiedID == entry.id { copiedID = nil }
        }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    let copied: Bool
    let onCopy: () -> Void
    let onDelete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(entry.text)
                .font(.system(size: 12.5))
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if copied {
                    Label("Copied", systemImage: "checkmark").foregroundStyle(.green)
                } else if hovering {
                    Image(systemName: "doc.on.doc").foregroundStyle(.secondary)
                } else {
                    Text(entry.date.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))
            .labelStyle(.titleAndIcon)
            .frame(minWidth: 52, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hovering ? 0.07 : 0)))
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onCopy)
        .help("Click to copy")
        .contextMenu {
            Button("Copy", action: onCopy)
            Button("Delete", role: .destructive, action: onDelete)
        }
    }
}
