import AppKit
import SwiftUI

struct SpotlightQuickAdd: View {
    @EnvironmentObject private var store: AppStore
    @Binding var isPresented: Bool
    var onOpenFile: () -> Void

    @Namespace private var spotlightNS
    @State private var text = ""
    @State private var showActions = false
    @State private var clipboardMagnet: String?
    @FocusState private var focused: Bool

    private var trimmed: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.22)
                .ignoresSafeArea()
                .transition(.opacity)
                .onTapGesture { close() }

            GlassGroup(spacing: 12) {
                VStack(spacing: 10) {
                    searchBar
                    if showActions {
                        actionsPanel
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                }
                .frame(width: 540)
            }
            .padding(.top, 96)
            .padding(.horizontal, 24)
            .transition(
                .opacity
                    .combined(with: .scale(scale: 0.92, anchor: .top))
                    .combined(with: .offset(y: -14))
            )
        }
        .onAppear {
            detectClipboardMagnet()
            focused = true
            withAnimation(.spring(response: 0.36, dampingFraction: 0.8)) {
                showActions = true
            }
        }
        .onExitCommand {
            close()
        }
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            Image(systemName: isHTTPLink ? "arrow.down.circle.fill" : "link")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.tint)

            TextField(L("magnet.placeholder"), text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .focused($focused)
                .onSubmit(add)

            if !trimmed.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Button(L("magnet.add")) {
                    add()
                }
                .glassButton(prominent: true)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
            } else {
                Button {
                    close()
                } label: {
                    Text("esc")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .glassSurface(RoundedRectangle(cornerRadius: 22, style: .continuous), interactive: true)
        .glassID("spotlight-bar", in: spotlightNS)
    }

    private var actionsPanel: some View {
        VStack(alignment: .leading, spacing: 2) {
            actionRow(
                icon: "doc.on.clipboard",
                title: L("empty.paste"),
                subtitle: clipboardMagnet != nil ? previewMagnet(clipboardMagnet!) : nil,
                shortcut: "⌘V"
            ) {
                pasteAndFillOrAdd()
            }

            actionRow(
                icon: "folder",
                title: L("header.open_file"),
                subtitle: nil,
                shortcut: nil
            ) {
                close()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    onOpenFile()
                }
            }
        }
        .padding(8)
        .glassSurface(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .glassID("spotlight-actions", in: spotlightNS)
        .glassMorphTransition()
    }

    private func actionRow(
        icon: String,
        title: String,
        subtitle: String?,
        shortcut: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 8)

                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(SpotlightRowButtonStyle())
    }

    private var isHTTPLink: Bool {
        let lower = trimmed.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    private func detectClipboardMagnet() {
        if let value = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           value.lowercased().hasPrefix("magnet:") || value.lowercased().hasPrefix("http://") || value.lowercased().hasPrefix("https://") {
            clipboardMagnet = value
        } else {
            clipboardMagnet = nil
        }
    }

    private func previewMagnet(_ value: String) -> String {
        if let range = value.range(of: "dn="),
           let tail = value[range.upperBound...].split(separator: "&").first {
            return String(tail).removingPercentEncoding ?? value
        }
        return value
    }

    private func pasteAndFillOrAdd() {
        if let value = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !value.isEmpty {
            store.addLink(value)
            close()
        } else {
            store.errorMessage = L("error.not_magnet")
            close()
        }
    }

    private func add() {
        guard !trimmed.isEmpty else { return }
        store.addLink(trimmed)
        close()
    }

    private func close() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            showActions = false
            isPresented = false
        }
    }
}

private struct SpotlightRowButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        configuration.isPressed
                            ? Color.accentColor.opacity(0.22)
                            : (hovering ? Color.primary.opacity(0.08) : Color.clear)
                    )
            )
            .onHover { hovering = $0 }
    }
}
