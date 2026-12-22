import AppKit
import SwiftUI

struct LicenseCatalog: Decodable {
    let items: [LicenseEntry]
    let texts: [String: String]

    static func load() -> LicenseCatalog {
        guard let url = Bundle.main.url(forResource: "ThirdPartyLicenses", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(LicenseCatalog.self, from: data)
        else {
            return LicenseCatalog(items: [], texts: [:])
        }
        return decoded
    }

    func text(for entry: LicenseEntry) -> String {
        texts[entry.textId] ?? ""
    }
}

struct LicenseEntry: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let version: String
    let license: String
    let category: String
    let author: String?
    let url: String?
    let notice: String?
    let textId: String
}

struct LicensesTab: View {
    @State private var catalog = LicenseCatalog.load()
    @State private var query = ""
    @State private var selected: LicenseEntry?

    private var appItems: [LicenseEntry] {
        catalog.items.filter { $0.category == "app" }
    }

    private var coreAndDataItems: [LicenseEntry] {
        catalog.items.filter { $0.category == "core" || $0.category == "data" }
    }

    private var dependencyItems: [LicenseEntry] {
        let deps = catalog.items.filter { $0.category == "dependency" }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return deps }
        return deps.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || $0.license.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        Form {
            Section(L("licenses.section.app")) {
                ForEach(appItems) { entry in
                    row(entry)
                }
            }

            Section(L("licenses.section.core")) {
                ForEach(coreAndDataItems) { entry in
                    row(entry)
                }
            }

            Section {
                TextField(L("licenses.search"), text: $query)
                    .textFieldStyle(.roundedBorder)

                ForEach(dependencyItems) { entry in
                    row(entry)
                }
            } header: {
                Text(L("licenses.section.deps", dependencyItems.count))
            }
        }
        .formStyle(.grouped)
        .sheet(item: $selected) { entry in
            LicenseDetailSheet(entry: entry, fullText: catalog.text(for: entry))
        }
    }

    private func row(_ entry: LicenseEntry) -> some View {
        Button {
            selected = entry
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.name)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                        if entry.version != "bundled" {
                            Text(entry.version)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                    }
                    if let author = entry.author, !author.isEmpty {
                        Text(author)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 8)
                Text(entry.license)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct LicenseDetailSheet: View {
    let entry: LicenseEntry
    let fullText: String

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.name)
                        .font(.title3.weight(.semibold))
                    if entry.version != "bundled" {
                        Text(entry.version)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Spacer()
                    Text(entry.license)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                }

                HStack(spacing: 12) {
                    if let author = entry.author, !author.isEmpty {
                        Text(author)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let urlString = entry.url, let url = URL(string: urlString) {
                        Link(urlString, destination: url)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                if let notice = entry.notice, !notice.isEmpty {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.secondary.opacity(0.08))
                        )
                        .padding(.top, 4)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                Text(fullText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(16)
            }
            .background(Color(nsColor: .textBackgroundColor))

            Divider()

            HStack {
                Button {
                    let payload = [entry.notice, fullText].compactMap { $0 }.joined(separator: "\n\n")
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(payload, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    Label(copied ? L("diag.copied") : L("licenses.copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .glassButton()

                Spacer()

                Button(L("details.close")) {
                    dismiss()
                }
                .glassButton(prominent: true)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 620, height: 520)
    }
}
