import SwiftUI
import TuningCore

struct RoomMapView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                SectionTitle(title: "Room Map", subtitle: "Import speaker positions (CSV or JSON, Penguins Room Mapper files work too) and see them with your mic spots. Rows match the speaker table by name.")
                Spacer()
                Button("Import positions…") { model.importPositions() }.buttonStyle(AccentButtonStyle())
                Menu("Example files") {
                    Button("Example CSV…") { model.exportExample("csv") }
                    Button("Example JSON…") { model.exportExample("json") }
                }.frame(width: 130)
            }
            if let p = model.positions {
                HStack(alignment: .top, spacing: 16) {
                    RoomCanvas(positions: p, hovered: $hovered)
                        .frame(minHeight: 520)
                        .panel(padding: 10)
                    VStack(alignment: .leading, spacing: 8) {
                        CardTitle(text: "Distances from the seat", icon: "ruler")
                        ForEach(p.byDistance(), id: \.0) { name, d in
                            HStack {
                                Circle().fill(theme.color(forSpeaker: name)).frame(width: 8, height: 8)
                                Text(name).fontWeight(hovered == name ? .bold : .regular)
                                Spacer()
                                Text(String(format: "%.0f in", d)).font(.system(size: 12, design: .monospaced))
                                Text(String(format: "%.2f ms", d / 13.504)).font(.system(size: 12, design: .monospaced)).foregroundStyle(theme.textDim)
                            }
                            .font(.system(size: 13))
                            .onHover { hovered = $0 ? name : nil }
                        }
                        if !p.unmatched.isEmpty {
                            Text("Not matched: \(p.unmatched.joined(separator: ", "))").font(.system(size: 11)).foregroundStyle(theme.warn)
                        }
                        Divider().overlay(theme.stroke)
                        Text("Units: inches. x across the room, y front to back, z up from the floor. Yaw left/right from straight ahead, pitch up/down.")
                            .font(.system(size: 11)).foregroundStyle(theme.textFaint).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: 300).panel()
                }
            } else {
                EmptyStateCard(icon: "map", title: "No positions yet",
                               message: "Import a CSV with speaker, x_in, y_in, z_in, yaw_deg, pitch_deg, or a JSON file with the same fields. Grab an example file from the menu above.",
                               actionTitle: "Import positions…") { model.importPositions() }
            }
        }
    }
}

struct RoomCanvas: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.theme) var theme
    var positions: RoomPositions
    @Binding var hovered: String?

    var body: some View {
        GeometryReader { geo in
            let w = positions.roomWidthIn ?? ((positions.speakers.map(\.x).max() ?? 140) + 10)
            let d = positions.roomDepthIn ?? ((positions.speakers.map(\.y).max() ?? 170) + 10)
            let scale = min((geo.size.width - 40) / w, (geo.size.height - 40) / d)
            let ox = (geo.size.width - w * scale) / 2, oy = (geo.size.height - d * scale) / 2
            let pt: (Double, Double) -> CGPoint = { x, y in CGPoint(x: ox + x * scale, y: oy + y * scale) }
            ZStack {
                Canvas { ctx, _ in
                    // Room outline
                    if let floor = positions.floor, floor.count > 2 {
                        var path = Path()
                        path.move(to: pt(floor[0][0], floor[0][1]))
                        for f in floor.dropFirst() { path.addLine(to: pt(f[0], f[1])) }
                        path.closeSubpath()
                        ctx.fill(path, with: .color(theme.panelRaised.opacity(0.5)))
                        ctx.stroke(path, with: .color(theme.textFaint), lineWidth: 2)
                    } else {
                        let r = CGRect(x: ox, y: oy, width: w * scale, height: d * scale)
                        ctx.fill(Path(roundedRect: r, cornerRadius: 6), with: .color(theme.panelRaised.opacity(0.5)))
                        ctx.stroke(Path(roundedRect: r, cornerRadius: 6), with: .color(theme.textFaint), lineWidth: 2)
                    }
                    // Grid every 12 in
                    var gx = 0.0
                    while gx <= w { var p = Path(); p.move(to: pt(gx, 0)); p.addLine(to: pt(gx, d)); ctx.stroke(p, with: .color(theme.graphGrid), lineWidth: 0.5); gx += 12 }
                    var gy = 0.0
                    while gy <= d { var p = Path(); p.move(to: pt(0, gy)); p.addLine(to: pt(w, gy)); ctx.stroke(p, with: .color(theme.graphGrid), lineWidth: 0.5); gy += 12 }
                    ctx.draw(Text("FRONT").font(.system(size: 10, weight: .bold)).foregroundColor(theme.textFaint), at: pt(w / 2, 0).applying(.init(translationX: 0, y: -10)))
                    // Seat + 12–16 inch bubble
                    let seat = positions.seat ?? [w / 2, d * 0.6, 46]
                    let sp = pt(seat[0], seat[1])
                    for (r, a) in [(16.0, 0.10), (12.0, 0.18)] {
                        let rr = r * scale
                        ctx.fill(Path(ellipseIn: CGRect(x: sp.x - rr, y: sp.y - rr, width: rr * 2, height: rr * 2)), with: .color(theme.accent.opacity(a)))
                    }
                    // Lines from seat to hovered speaker
                    if let h = hovered, let s = positions.speakers.first(where: { $0.speaker == h }) {
                        var p = Path(); p.move(to: sp); p.addLine(to: pt(s.x, s.y))
                        ctx.stroke(p, with: .color(theme.color(forSpeaker: h)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                    }
                    // Mics: from the file, or the rig's mic slots around the seat
                    let micPts: [(String, [Double])] = positions.mics.isEmpty
                        ? model.rig.mics.map { ($0.name, [seat[0] + $0.offsetInches[0], seat[1] - $0.offsetInches[1], seat[2]]) }
                        : positions.mics.map { ($0.label, $0.position) }
                    for (label, m) in micPts {
                        let c = pt(m[0], m[1])
                        ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)), with: .color(theme.text))
                        if !positions.mics.isEmpty && positions.mics.count < 6 { ctx.draw(Text(label).font(.system(size: 8)).foregroundColor(theme.textDim), at: c.applying(.init(translationX: 0, y: 10))) }
                    }
                    // Speakers with aim
                    for s in positions.speakers {
                        let c = pt(s.x, s.y)
                        let col = theme.color(forSpeaker: s.speaker)
                        let yaw = s.yawDeg * .pi / 180
                        var aim = Path(); aim.move(to: c); aim.addLine(to: CGPoint(x: c.x + CGFloat(sin(yaw)) * 22, y: c.y + CGFloat(cos(yaw)) * 22))
                        ctx.stroke(aim, with: .color(col.opacity(0.6)), lineWidth: 2)
                        let isHeight = s.z > 70
                        let r: CGFloat = hovered == s.speaker ? 13 : 10
                        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                        ctx.fill(isHeight ? Path(ellipseIn: rect) : Path(roundedRect: rect, cornerRadius: 4), with: .color(col))
                        ctx.draw(Text(s.speaker).font(.system(size: 9, weight: .bold)).foregroundColor(.black), at: c)
                    }
                }
            }
        }
    }
}
