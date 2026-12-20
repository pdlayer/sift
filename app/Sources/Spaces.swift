import SwiftUI

struct TorrentSpace: Identifiable, Codable, Equatable, Hashable {
    let id: UUID
    var name: String
    var symbol: String
    var colorKey: String

    var color: Color {
        switch colorKey {
        case "blue": return .blue
        case "purple": return .purple
        case "pink": return .pink
        case "orange": return .orange
        case "green": return .green
        case "teal": return .teal
        case "red": return .red
        default: return .accentColor
        }
    }

    static let palette: [(String, Color)] = [
        ("blue", .blue),
        ("purple", .purple),
        ("pink", .pink),
        ("orange", .orange),
        ("green", .green),
        ("teal", .teal),
        ("red", .red),
    ]

    static let symbols: [String] = [
        "folder.fill",
        "film.fill",
        "gamecontroller.fill",
        "music.note",
        "book.fill",
        "shippingbox.fill",
        "wrench.and.screwdriver.fill",
        "sparkles",
    ]
}

@MainActor
final class SpaceStore: ObservableObject {
    static let shared = SpaceStore()

    @Published private(set) var spaces: [TorrentSpace] = []
    @Published private(set) var assignments: [String: UUID] = [:]

    private let spacesKey = "sift.spaces.v1"
    private let assignmentsKey = "sift.spaceAssignments.v1"

    private init() {
        load()
    }

    func create(name: String, symbol: String, colorKey: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        spaces.append(TorrentSpace(id: UUID(), name: trimmed, symbol: symbol, colorKey: colorKey))
        save()
    }

    func update(id: UUID, name: String, symbol: String, colorKey: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = spaces.firstIndex(where: { $0.id == id }) else { return }
        spaces[idx].name = trimmed
        spaces[idx].symbol = symbol
        spaces[idx].colorKey = colorKey
        save()
    }

    func delete(_ space: TorrentSpace) {
        spaces.removeAll { $0.id == space.id }
        assignments = assignments.filter { $0.value != space.id }
        save()
    }

    func assign(infoHash: String, to spaceID: UUID?) {
        if let spaceID {
            assignments[infoHash] = spaceID
        } else {
            assignments.removeValue(forKey: infoHash)
        }
        save()
    }

    func spaceID(for infoHash: String) -> UUID? {
        assignments[infoHash]
    }

    func count(in space: TorrentSpace, torrents: [TorrentSnapshot]) -> Int {
        torrents.filter { assignments[$0.infoHash] == space.id }.count
    }

    private func load() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: spacesKey),
           let decoded = try? JSONDecoder().decode([TorrentSpace].self, from: data) {
            spaces = decoded
        }
        if let data = defaults.data(forKey: assignmentsKey),
           let decoded = try? JSONDecoder().decode([String: UUID].self, from: data) {
            assignments = decoded
        }
    }

    private func save() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(spaces) {
            defaults.set(data, forKey: spacesKey)
        }
        if let data = try? JSONEncoder().encode(assignments) {
            defaults.set(data, forKey: assignmentsKey)
        }
    }
}

struct NewSpaceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var spaceStore = SpaceStore.shared

    var editing: TorrentSpace? = nil

    @State private var name = ""
    @State private var symbol = TorrentSpace.symbols[0]
    @State private var colorKey = TorrentSpace.palette[0].0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(editing == nil ? L("space.new.title") : L("space.edit.title"))
                .font(.headline)

            TextField(L("space.new.placeholder"), text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(save)

            VStack(alignment: .leading, spacing: 8) {
                Text(L("space.new.icon"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(TorrentSpace.symbols, id: \.self) { sym in
                        Button {
                            symbol = sym
                        } label: {
                            Image(systemName: sym)
                                .font(.system(size: 14))
                                .frame(width: 30, height: 30)
                                .background(
                                    symbol == sym
                                        ? Color.accentColor.opacity(0.2)
                                        : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .foregroundStyle(symbol == sym ? Color.accentColor : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L("space.new.color"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(TorrentSpace.palette, id: \.0) { key, color in
                        Button {
                            colorKey = key
                        } label: {
                            Circle()
                                .fill(color)
                                .frame(width: 22, height: 22)
                                .overlay {
                                    if colorKey == key {
                                        Circle()
                                            .strokeBorder(.white, lineWidth: 2)
                                            .padding(2)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                Spacer()
                Button(L("magnet.cancel")) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(editing == nil ? L("space.new.create") : L("space.edit.save")) {
                    save()
                }
                .keyboardShortcut(.defaultAction)
                .glassButton(prominent: true)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 360)
        .onAppear {
            if let editing {
                name = editing.name
                symbol = editing.symbol
                colorKey = editing.colorKey
            }
            focused = true
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let editing {
            spaceStore.update(id: editing.id, name: trimmed, symbol: symbol, colorKey: colorKey)
        } else {
            spaceStore.create(name: trimmed, symbol: symbol, colorKey: colorKey)
        }
        dismiss()
    }
}
