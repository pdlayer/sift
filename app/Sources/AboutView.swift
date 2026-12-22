import AppKit
import SwiftUI

struct AboutView: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    var body: some View {
        VStack(spacing: 14) {
            AnimatedSiftIcon(size: 108)
                .padding(.top, 8)

            VStack(spacing: 3) {
                Text("Sift")
                    .font(.system(size: 22, weight: .bold))

                Text(L("about.version", version, build))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            HStack(spacing: 10) {
                if let url = URL(string: "https://github.com/pdlayer/sift") {
                    Link("GitHub", destination: url)
                        .font(.caption)
                }
                Text("·")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text("BSD-3-Clause")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 28)
        .padding(.top, 26)
        .padding(.bottom, 22)
        .frame(width: 280)
        .background(WindowDragEnabler())
    }
}

private struct WindowDragEnabler: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { view.window?.isMovableByWindowBackground = true }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

private enum PieceState {
    case waiting, downloading, downloaded
}

struct AnimatedSiftIcon: View {
    var size: CGFloat = 108

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var states: [PieceState] = Self.initialStates

    // Matches app/Resources/icon-source/foreground.svg
    private static let initialStates: [PieceState] = [
        .downloading, .downloaded, .downloaded,
        .waiting,     .downloaded, .waiting,
        .downloaded,  .downloaded, .downloading,
    ]

    private static let background = LinearGradient(
        colors: [
            Color(red: 0.20784, green: 0.22353, blue: 0.26667),
            Color(red: 0.06667, green: 0.07451, blue: 0.09412),
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    private static let blue = LinearGradient(
        colors: [
            Color(red: 0.42745, green: 0.81569, blue: 1.0),
            Color(red: 0.11765, green: 0.48627, blue: 1.0),
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    private static let white = LinearGradient(
        colors: [.white, Color(red: 0.80784, green: 0.84314, blue: 0.90196)],
        startPoint: .top,
        endPoint: .bottom
    )

    var body: some View {
        let squircle = RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
        let pad = size * (172.0 / 1024.0)
        let gap = size * (40.0 / 1024.0)
        let cell = size * (200.0 / 1024.0)

        ZStack {
            squircle
                .fill(Self.background)
                .overlay(
                    squircle.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.22), .white.opacity(0.04)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
                )

            VStack(spacing: gap) {
                ForEach(0..<3, id: \.self) { row in
                    HStack(spacing: gap) {
                        ForEach(0..<3, id: \.self) { col in
                            tile(states[row * 3 + col], size: cell)
                        }
                    }
                }
            }
            .padding(pad)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.32), radius: 12, y: 6)
        .task(id: reduceMotion) {
            await animateLoop()
        }
        .accessibilityLabel("Sift")
    }

    private func tile(_ state: PieceState, size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        return ZStack {
            shape.fill(Color.white.opacity(0.20))
            shape.fill(Self.white)
                .opacity(state == .downloading ? 0.95 : 0)
                .shadow(
                    color: Color(red: 0.72, green: 0.90, blue: 1.0).opacity(state == .downloading ? 0.65 : 0),
                    radius: size * 0.30
                )
            shape.fill(Self.blue)
                .opacity(state == .downloaded ? 1 : 0)
                .shadow(
                    color: Color(red: 0.22, green: 0.60, blue: 1.0).opacity(state == .downloaded ? 0.40 : 0),
                    radius: size * 0.22
                )
        }
        .frame(width: size, height: size)
        .animation(.easeInOut(duration: 0.75), value: state)
    }

    private func animateLoop() async {
        guard !reduceMotion else {
            states = Self.initialStates
            return
        }

        // Advance one random tile per tick: waiting -> downloading -> downloaded -> waiting.
        var last = -1
        while !Task.isCancelled {
            let doneCount = states.filter { $0 == .downloaded }.count
            let candidates = (0..<9).filter { i in
                i != last && (states[i] != .downloaded || doneCount > 2)
            }
            guard let idx = candidates.randomElement() else { continue }
            last = idx

            switch states[idx] {
            case .waiting:     states[idx] = .downloading
            case .downloading: states[idx] = .downloaded
            case .downloaded:  states[idx] = .waiting
            }

            try? await Task.sleep(for: .milliseconds(Int.random(in: 380...650)))
        }
    }
}
