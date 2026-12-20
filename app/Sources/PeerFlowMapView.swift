import SwiftUI

struct PeerFlowMapView: View {
    let peers: [TorrentPeer]
    let locations: [String: GeoLocation]
    let selfLocation: GeoLocation?
    let downloadDeltas: [String: UInt64]
    let uploadDeltas: [String: UInt64]

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredPeer: TorrentPeer?
    @State private var hoveredPoint: CGPoint = .zero

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { context, canvasSize in
                        drawGrid(in: &context, size: canvasSize)
                        drawLand(in: &context, size: canvasSize)

                        let homeGeo = selfLocation ?? GeoLocation(lat: 52.5, lon: 13.4, countryCode: "", country: "", city: "")
                        let home = project(lat: homeGeo.lat, lon: homeGeo.lon, size: canvasSize)

                        for (index, peer) in peers.enumerated() {
                            guard let geo = locations[peer.ip] else { continue }
                            let point = project(lat: geo.lat, lon: geo.lon, size: canvasSize)
                            let isLive = peer.state == "live"
                            let isHovered = hoveredPeer?.addr == peer.addr
                            let dl = downloadDeltas[peer.addr] ?? 0
                            let ul = uploadDeltas[peer.addr] ?? 0
                            let hasDl = dl > 0 || (isLive && peer.downloadedBytes > 0)
                            let hasUl = ul > 0

                            let control = arcControlPoint(from: point, to: home, size: canvasSize)
                            var path = Path()
                            path.move(to: point)
                            path.addQuadCurve(to: home, control: control)

                            let lineColor: Color = isHovered
                                ? Color.accentColor.opacity(0.9)
                                : (hasDl
                                    ? Color.accentColor.opacity(0.5)
                                    : (isLive ? Color.secondary.opacity(0.3) : Color.secondary.opacity(0.14)))
                            context.stroke(path, with: .color(lineColor), lineWidth: isHovered ? 2.2 : (hasDl ? 1.5 : 0.9))

                            if hasDl {
                                let speed = dl > 0 ? min(1.3, 0.45 + log10(Double(dl) + 1) * 0.14) : 0.35
                                let phaseOffset = Double(index) * 0.27
                                let count = dl > 50_000 ? 3 : (dl > 0 ? 2 : 1)
                                for p in 0..<count {
                                    let t = (time * speed + phaseOffset + Double(p) / Double(count))
                                        .truncatingRemainder(dividingBy: 1.0)
                                    let pos = quadPoint(from: point, control: control, to: home, t: t)
                                    context.fill(
                                        Path(ellipseIn: CGRect(x: pos.x - 5, y: pos.y - 5, width: 10, height: 10)),
                                        with: .color(Color.accentColor.opacity(0.26))
                                    )
                                    context.fill(
                                        Path(ellipseIn: CGRect(x: pos.x - 2.3, y: pos.y - 2.3, width: 4.6, height: 4.6)),
                                        with: .color(Color.accentColor)
                                    )
                                }
                            }

                            if hasUl {
                                let t = (time * 0.55 + Double(index) * 0.19)
                                    .truncatingRemainder(dividingBy: 1.0)
                                let pos = quadPoint(from: home, control: control, to: point, t: t)
                                context.fill(
                                    Path(ellipseIn: CGRect(x: pos.x - 2, y: pos.y - 2, width: 4, height: 4)),
                                    with: .color(Color.green.opacity(0.9))
                                )
                            }

                            let nodeColor: Color = isLive ? .accentColor : .secondary.opacity(0.6)
                            if isHovered || (isLive && dl > 0) {
                                let pulse = isHovered ? 8.0 : (5 + 4 * ((sin(time * 3.5 + Double(index)) + 1) / 2))
                                context.fill(
                                    Path(ellipseIn: CGRect(x: point.x - pulse, y: point.y - pulse, width: pulse * 2, height: pulse * 2)),
                                    with: .color(nodeColor.opacity(isHovered ? 0.35 : 0.18))
                                )
                            }
                            let nodeSize: CGFloat = isHovered ? 8 : 6
                            context.fill(
                                Path(ellipseIn: CGRect(x: point.x - nodeSize / 2, y: point.y - nodeSize / 2, width: nodeSize, height: nodeSize)),
                                with: .color(nodeColor)
                            )
                        }

                        if selfLocation != nil || peers.contains(where: { locations[$0.ip] != nil }) {
                            let ringRadius = 7 + 5 * ((sin(time * 2.4) + 1) / 2)
                            context.fill(
                                Path(ellipseIn: CGRect(x: home.x - ringRadius, y: home.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2)),
                                with: .color(Color.green.opacity(0.18))
                            )
                            context.fill(
                                Path(ellipseIn: CGRect(x: home.x - 4.5, y: home.y - 4.5, width: 9, height: 9)),
                                with: .color(.white)
                            )
                            context.fill(
                                Path(ellipseIn: CGRect(x: home.x - 3.2, y: home.y - 3.2, width: 6.4, height: 6.4)),
                                with: .color(.green)
                            )
                        }
                    }
                }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let loc):
                        updateHover(at: loc, size: size)
                    case .ended:
                        hoveredPeer = nil
                    }
                }

                if let peer = hoveredPeer {
                    tooltipView(for: peer)
                        .position(
                            x: min(max(hoveredPoint.x, 100), max(100, size.width - 100)),
                            y: hoveredPoint.y < 58 ? hoveredPoint.y + 34 : hoveredPoint.y - 32
                        )
                        .allowsHitTesting(false)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.03) : Color.black.opacity(0.025))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func tooltipView(for peer: TorrentPeer) -> some View {
        let geo = locations[peer.ip]
        let dl = downloadDeltas[peer.addr] ?? 0
        let ul = uploadDeltas[peer.addr] ?? 0
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(geo?.flag ?? "🌐")
                    .font(.caption)
                Text(geo?.shortLabel.isEmpty == false ? geo!.shortLabel : peer.ip)
                    .font(.caption.weight(.semibold))
            }
            Text(peer.ip)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
            if dl > 0 || ul > 0 {
                HStack(spacing: 8) {
                    if dl > 0 {
                        Text("↓ \(formatSpeed(dl))")
                            .foregroundStyle(Color.accentColor)
                    }
                    if ul > 0 {
                        Text("↑ \(formatSpeed(ul))")
                            .foregroundStyle(.green)
                    }
                }
                .font(.caption2.weight(.medium))
                .monospacedDigit()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
    }

    private func updateHover(at location: CGPoint, size: CGSize) {
        var best: (peer: TorrentPeer, point: CGPoint, dist: CGFloat)?
        for peer in peers {
            guard let geo = locations[peer.ip] else { continue }
            let pt = project(lat: geo.lat, lon: geo.lon, size: size)
            let d = hypot(pt.x - location.x, pt.y - location.y)
            if d < 18, best == nil || d < best!.dist {
                best = (peer, pt, d)
            }
        }
        hoveredPeer = best?.peer
        if let pt = best?.point {
            hoveredPoint = pt
        }
    }

    private func project(lat: Double, lon: Double, size: CGSize) -> CGPoint {
        let minLat = -58.0
        let maxLat = 82.0
        let clampedLat = max(minLat, min(maxLat, lat))
        let padX: CGFloat = 10
        let padY: CGFloat = 8
        let drawW = max(1, size.width - padX * 2)
        let drawH = max(1, size.height - padY * 2)
        let x = padX + (lon + 180.0) / 360.0 * drawW
        let y = padY + (maxLat - clampedLat) / (maxLat - minLat) * drawH
        return CGPoint(x: x, y: y)
    }

    private func arcControlPoint(from a: CGPoint, to b: CGPoint, size: CGSize) -> CGPoint {
        let midX = (a.x + b.x) * 0.5
        let midY = (a.y + b.y) * 0.5
        let dist = hypot(b.x - a.x, b.y - a.y)
        let lift = min(size.height * 0.28, dist * 0.22)
        return CGPoint(x: midX, y: max(6, midY - lift))
    }

    private func quadPoint(from p0: CGPoint, control p1: CGPoint, to p2: CGPoint, t: Double) -> CGPoint {
        let u = 1 - t
        let x = u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x
        let y = u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y
        return CGPoint(x: x, y: y)
    }

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        let color = Color.primary.opacity(0.04)
        var grid = Path()
        for lat in stride(from: -40.0, through: 60.0, by: 20.0) {
            let y = project(lat: lat, lon: 0, size: size).y
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: size.width, y: y))
        }
        for lon in stride(from: -150.0, through: 150.0, by: 30.0) {
            let x = project(lat: 0, lon: lon, size: size).x
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: size.height))
        }
        context.stroke(grid, with: .color(color), lineWidth: 0.5)
    }

    private func drawLand(in context: inout GraphicsContext, size: CGSize) {
        let fill = colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.09)
        let stroke = colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.14)
        var combined = Path()
        for ring in Self.worldPolygons {
            guard let first = ring.first else { continue }
            var poly = Path()
            poly.move(to: project(lat: first[1], lon: first[0], size: size))
            for pt in ring.dropFirst() {
                poly.addLine(to: project(lat: pt[1], lon: pt[0], size: size))
            }
            poly.closeSubpath()
            combined.addPath(poly)
        }
        context.fill(combined, with: .color(fill))
        context.stroke(combined, with: .color(stroke), lineWidth: 0.5)
    }

    private static let worldPolygons: [[[Double]]] = {
        guard let url = Bundle.main.url(forResource: "world-land", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let polys = try? JSONDecoder().decode([[[Double]]].self, from: data) else {
            return []
        }
        return polys
    }()
}
