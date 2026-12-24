import AppKit
import SwiftUI

public enum ByteState: String, CaseIterable, Sendable {
    case idle, chomping, celebrating, sleeping
}

/// Everything that differs between states, as numbers, so any two states can be blended.
struct BytePose: Equatable {
    var feeding = 0.0, happy = 0.0, asleep = 0.0

    init(_ state: ByteState) {
        switch state {
        case .idle: break
        case .chomping: feeding = 1
        case .celebrating: happy = 1
        case .sleeping: asleep = 1
        }
    }

    func mixed(with other: BytePose, _ t: Double) -> BytePose {
        var pose = self
        pose.feeding += (other.feeding - feeding) * t
        pose.happy += (other.happy - happy) * t
        pose.asleep += (other.asleep - asleep) * t
        return pose
    }
}

/// Pure drawing of Byte in a 240x200 design space: same inputs, same pixels.
enum ByteArt {
    static let aspect: CGFloat = 1.2
    static let body = Color(hex: 0x0E1513)
    static let rim = Color(hex: 0x4A625B)
    static let mint = Color(hex: 0x5CF2B8)
    static let tooth = Color(hex: 0xF4FFF9)
    static let gold = Color(hex: 0xFFC83D)
    static let goldDark = Color(hex: 0xA66F00)
    static let emerald = Color(hex: 0x17C98B)
    private static let chompPeriod = 0.9

    /// Time that shows each state at its most readable. Used for stills and Reduce Motion.
    static func stillTime(_ state: ByteState) -> Double {
        switch state {
        case .idle: 0.5
        case .chomping: chompPeriod * 0.24
        case .celebrating: 0.42
        case .sleeping: 1.3
        }
    }

    static func draw(_ context: GraphicsContext, size: CGSize, pose: BytePose, time: Double, look: CGPoint) {
        var g = context
        let scale = min(size.width / 240, size.height / 200)
        g.translateBy(x: (size.width - 240 * scale) / 2, y: (size.height - 200 * scale) / 2)
        g.scaleBy(x: scale, y: scale)

        let phase = (time / chompPeriod).truncatingRemainder(dividingBy: 1)
        // Jaw: opens while the block flies in, snaps shut at 0.55, then chews once.
        let bite: Double = phase < 0.2 ? smooth(phase / 0.2)
            : phase < 0.55 ? 1
            : phase < 0.63 ? 1 - smooth((phase - 0.55) / 0.08)
            : 0.3 * max(0, sin((phase - 0.63) / 0.37 * .pi))
        let impact = phase > 0.6 && phase < 0.85 ? sin((phase - 0.6) / 0.25 * .pi) : 0

        let breath = sin(time * (1.9 - pose.asleep * 0.8))
        let hop = pose.happy * abs(sin(time * 5.2)) * 8
        let squash = breath * (0.012 + 0.014 * pose.asleep)
            + pose.feeding * (impact * 0.09 - bite * 0.04)
            + pose.happy * (0.05 - abs(sin(time * 5.2)) * 0.09)
        let jaw = pose.feeding * bite * 8 + pose.happy * 6 + pose.asleep * max(0, breath) * 2

        // Floor shadow stays put while Byte hops.
        let shadowWidth = 112.0 * (1 - hop / 60)
        g.fill(Path(ellipseIn: CGRect(x: 120 - shadowWidth / 2, y: 186, width: shadowWidth, height: 11)),
               with: .color(.black.opacity(0.18)))


        var b = g
        b.translateBy(x: 120, y: 188 - hop)
        b.scaleBy(x: 1 + squash, y: 1 - squash)
        b.translateBy(x: -120, y: -188)
        drawBody(b, pose: pose, time: time, look: look, jaw: jaw)

        drawBlock(g, phase: phase, amount: pose.feeding)
        drawPellets(g, time: time, amount: pose.feeding)
        drawConfetti(g, time: time, amount: pose.happy)
        drawZs(g, time: time, amount: pose.asleep)
    }

    private static func drawBody(_ g: GraphicsContext, pose: BytePose, time: Double, look: CGPoint, jaw: Double) {
        // Antennae
        let droop = pose.asleep * 9
        for side in [-1.0, 1.0] {
            let sway = sin(time * 2.3 + side) * 2.5
            let base = CGPoint(x: 120 + side * 20, y: 46)
            let tip = CGPoint(x: 120 + side * (32 + droop) + sway, y: 19 + droop)
            var stalk = Path()
            stalk.move(to: base)
            stalk.addQuadCurve(to: tip, control: CGPoint(x: base.x + side * 2, y: tip.y + 6))
            g.stroke(stalk, with: .color(rim), style: StrokeStyle(lineWidth: 8, lineCap: .round))
            g.stroke(stalk, with: .color(body), style: StrokeStyle(lineWidth: 4, lineCap: .round))
            let dot = circle(tip.x, tip.y, 7.5)
            g.fill(dot, with: .color(mint))
            g.stroke(dot, with: .color(body), lineWidth: 2.5)
        }

        let capsule = Path(roundedRect: CGRect(x: 64, y: 36, width: 112, height: 144), cornerRadius: 56, style: .circular)
        g.fill(capsule, with: .color(body))
        g.stroke(capsule, with: .color(rim), lineWidth: 3.5)
        var shine = Path()
        shine.addArc(center: CGPoint(x: 120, y: 92), radius: 47, startAngle: .degrees(196), endAngle: .degrees(238), clockwise: false)
        g.stroke(shine, with: .color(.white.opacity(0.28 * (1 - pose.asleep))), style: StrokeStyle(lineWidth: 6, lineCap: .round))

        drawEyes(g, pose: pose, time: time, look: look)
        drawJaw(g, open: jaw)
        drawMask(g, amount: pose.asleep)
    }

    private static func drawEyes(_ g: GraphicsContext, pose: BytePose, time: Double, look: CGPoint) {
        let cycle = time.truncatingRemainder(dividingBy: 3.7)
        let blink = cycle > 3.52 ? abs(cycle - 3.61) / 0.09 : 1.0
        let open = max(0.08, blink)
        // While feeding, Byte watches the incoming block.
        let x = look.x + (-0.9 - look.x) * pose.feeding
        let y = look.y + (0.5 - look.y) * pose.feeding

        for center in [97.0, 143.0] {
            var eye = g
            eye.opacity = pose.happy < 0.5 && pose.asleep < 0.4 ? 1 : 0
            eye.translateBy(x: center, y: 86)
            eye.scaleBy(x: 1, y: open * max(0.08, 1 - max(pose.happy * 2, pose.asleep * 2.5)))
            eye.fill(circle(0, 0, 20), with: .color(mint))
            eye.fill(circle(x * 7, y * 7, 11.5), with: .color(body))
            eye.fill(circle(x * 7 + 4, y * 7 - 5, 4.2), with: .color(.white))
            eye.fill(circle(x * 7 - 4, y * 7 + 4, 1.8), with: .color(.white.opacity(0.85)))

            var arc = g
            arc.opacity = pose.happy < 0.5 ? 0 : 1
            var smile = Path()
            smile.move(to: CGPoint(x: center - 16, y: 93))
            smile.addQuadCurve(to: CGPoint(x: center + 16, y: 93), control: CGPoint(x: center, y: 64))
            arc.stroke(smile, with: .color(mint), style: StrokeStyle(lineWidth: 8, lineCap: .round))
        }
    }

    private static func drawJaw(_ g: GraphicsContext, open: Double) {
        let top = 126.0
        let gap = 13.0 + open
        for i in 0..<5 {
            let x = 76.0 + Double(i) * 19
            g.fill(Path(roundedRect: CGRect(x: x, y: top - 3, width: 12, height: 10), cornerRadius: 2.5), with: .color(tooth))
        }
        let plateTop = top + gap
        // Wide plate across the lower third, rounded underneath to follow the capsule.
        let plate = Path(roundedRect: CGRect(x: 56, y: plateTop + 4, width: 128, height: 44),
                         cornerRadii: RectangleCornerRadii(topLeading: 8, bottomLeading: 30, bottomTrailing: 30, topTrailing: 8))
        g.fill(plate, with: .color(mint))
        g.stroke(plate, with: .color(body), lineWidth: 3.5)
        g.fill(Path(roundedRect: CGRect(x: 84, y: plateTop + 28, width: 72, height: 5), cornerRadius: 2.5),
               with: .color(body.opacity(0.22)))
        for i in 0..<4 {
            let x = 85.5 + Double(i) * 19
            g.fill(Path(roundedRect: CGRect(x: x, y: plateTop - 5, width: 12, height: 11), cornerRadius: 2.5), with: .color(tooth))
        }
        // Side hinge bolts ride on the plate, so an open jaw never leaves them behind.
        for x in [61.0, 179.0] {
            let y = plateTop + 9
            let bolt = circle(x, y, 10)
            g.fill(bolt, with: .color(mint))
            g.stroke(bolt, with: .color(body), lineWidth: 3.5)
            var slot = Path()
            slot.move(to: CGPoint(x: x - 4, y: y + 4))
            slot.addLine(to: CGPoint(x: x + 4, y: y - 4))
            g.stroke(slot, with: .color(body), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }

    private static func drawMask(_ g: GraphicsContext, amount: Double) {
        guard amount > 0.01 else { return }
        var m = g
        m.opacity = min(1, amount * 1.6)
        m.translateBy(x: 0, y: (amount - 1) * 34)
        let coral = Color(hex: 0xFF8266)
        let pads = Path(roundedRect: CGRect(x: 63, y: 69, width: 114, height: 32), cornerRadius: 14)
        m.fill(pads, with: .color(coral))
        m.stroke(pads, with: .color(body), lineWidth: 3)
        for center in [97.0, 143.0] {
            var lid = Path()
            lid.move(to: CGPoint(x: center - 12, y: 83))
            lid.addQuadCurve(to: CGPoint(x: center + 12, y: 83), control: CGPoint(x: center, y: 97))
            m.stroke(lid, with: .color(body), style: StrokeStyle(lineWidth: 4, lineCap: .round))
        }
    }

    private static func drawBlock(_ g: GraphicsContext, phase: Double, amount: Double) {
        guard amount > 0.01, phase < 0.58 else { return }
        let t = min(1, phase / 0.55)
        // Speed lines trail the block.
        if t < 0.6 {
            for (dy, length) in [(-10.0, 14.0), (2, 20), (13, 11)] {
                let px = 16 + 88 * t - 22, py = 156 - 16 * t - sin(t * .pi) * 14 + dy + 6
                var line = Path()
                line.move(to: CGPoint(x: px, y: py))
                line.addLine(to: CGPoint(x: px - length, y: py + 4))
                g.stroke(line, with: .color(goldDark.opacity(amount * 0.8)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            }
        }
        var c = g
        c.opacity = amount
        // Arc from the left edge into the mouth.
        let x = 16 + 88 * t
        let y = 156 - 16 * t - sin(t * .pi) * 14
        c.translateBy(x: x, y: y)
        c.rotate(by: .degrees(-40 + t * 130))
        // Shrinks as it goes down.
        let side = 34.0 * (1 - max(0, t - 0.72) * 2.6)
        let block = Path(roundedRect: CGRect(x: -side / 2, y: -side / 2, width: side, height: side), cornerRadius: 5)
        c.fill(block, with: .color(gold))
        c.stroke(block, with: .color(goldDark), lineWidth: 3)
        c.fill(Path(CGRect(x: -side / 4, y: -side / 6, width: side / 2, height: 3.5)), with: .color(goldDark))
        c.fill(Path(CGRect(x: -side / 4, y: side / 12, width: side / 3, height: 3.5)), with: .color(goldDark))
    }

    private static func drawPellets(_ g: GraphicsContext, time: Double, amount: Double) {
        guard amount > 0.01 else { return }
        for i in 0..<4 {
            let t = (time / chompPeriod + Double(i) * 0.25).truncatingRemainder(dividingBy: 1)
            var c = g
            c.opacity = amount * min(1, (1 - t) * 2.5)
            let x = 176 + 56 * t
            let y = 150 - sin(t * .pi) * 26 + t * 30
            let dot = circle(x, y, 5.5 - t * 1.5)
            c.fill(dot, with: .color(emerald))
            c.stroke(dot, with: .color(body), lineWidth: 1.5)
        }
    }

    private static func drawConfetti(_ g: GraphicsContext, time: Double, amount: Double) {
        guard amount > 0.01 else { return }
        let colors = [gold, mint, Color(hex: 0xFF8266), emerald]
        for i in 0..<26 {
            let seed = Double(i)
            let t = (time / 1.6 + (seed * 0.618).truncatingRemainder(dividingBy: 1) * 0.35).truncatingRemainder(dividingBy: 1)
            // Evenly fanned so no two pieces stack.
            let angle = -Double.pi / 2 + ((seed + 0.5) / 26 - 0.5) * 3.8
            let speed = 60 + (seed * 37).truncatingRemainder(dividingBy: 55)
            var c = g
            c.opacity = amount * min(1, (1 - t) * 3)
            let x = 120 + cos(angle) * (44 + speed * t * 1.2)
            let y = 62 + sin(angle) * (38 + speed * t * 0.8) + 100 * t * t
            if abs(x - 120) < 58, y > 34 { continue } // never over Byte's face
            let side = i % 3 == 0 ? 8.0 : 5.5
            c.fill(Path(CGRect(x: x, y: y, width: side, height: side)), with: .color(colors[i % colors.count]))
        }
    }

    private static func drawZs(_ g: GraphicsContext, time: Double, amount: Double) {
        guard amount > 0.01 else { return }
        for i in 0..<3 {
            let t = (time / 3 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
            let side = 6 + 10 * t
            let x = 172 + 52 * t
            let y = 72 - 66 * t
            var z = Path()
            z.move(to: CGPoint(x: x, y: y))
            z.addLine(to: CGPoint(x: x + side, y: y))
            z.addLine(to: CGPoint(x: x, y: y + side))
            z.addLine(to: CGPoint(x: x + side, y: y + side))
            var c = g
            c.opacity = amount * min(1, min(t * 5, (1 - t) * 3))
            c.stroke(z, with: .color(body), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            c.stroke(z, with: .color(mint), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
    }

    private static func circle(_ x: Double, _ y: Double, _ r: Double) -> Path {
        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    private static func smooth(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return x * x * (3 - 2 * x)
    }

    static func blendProgress(since: Date, now: Date) -> Double {
        smooth(now.timeIntervalSince(since) / 0.35)
    }

    /// Template silhouette for the menu bar: capsule, antennae, punched-out eyes and toothy jaw.
    static func menuBarImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 18), flipped: true) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            NSColor.black.setFill()
            NSColor.black.setStroke()
            for side in [-1.0, 1.0] {
                let stalk = NSBezierPath()
                stalk.lineWidth = 1.2
                stalk.move(to: NSPoint(x: 8 + side * 2, y: 5))
                stalk.line(to: NSPoint(x: 8 + side * 4.4, y: 1.8))
                stalk.stroke()
                NSBezierPath(ovalIn: NSRect(x: 8 + side * 4.4 - 1.5, y: 0.3, width: 3, height: 3)).fill()
            }
            NSBezierPath(roundedRect: NSRect(x: 2, y: 3.5, width: 12, height: 14.5), xRadius: 6, yRadius: 6).fill()
            cg.setBlendMode(.clear)
            for x in [3.9, 8.9] { NSBezierPath(ovalIn: NSRect(x: x, y: 6.6, width: 3.2, height: 3.2)).fill() }
            NSBezierPath(rect: NSRect(x: 2, y: 11.6, width: 12, height: 2.2)).fill()
            cg.setBlendMode(.normal)
            for x in [4.2, 7.1, 10.0] { NSBezierPath(rect: NSRect(x: x, y: 11.6, width: 1.8, height: 1.2)).fill() }
            return true
        }
        image.isTemplate = true
        return image
    }
}

// MARK: - Live view

/// Set to render stills: no timeline, no window probe, so offscreen renderers can draw everything.
private struct StillKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var byteStill: Bool {
        get { self[StillKey.self] }
        set { self[StillKey.self] = newValue }
    }
}

@MainActor @Observable
final class WindowProbe {
    var visible = true
    @ObservationIgnored weak var view: NSView?

    /// Direction from the view to the cursor, -1...1 on each axis (y down).
    func look() -> CGPoint {
        guard let view, let window = view.window else { return .zero }
        let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
        let mouse = NSEvent.mouseLocation
        func clamp(_ v: CGFloat) -> CGFloat { min(1, max(-1, v / 320)) }
        return CGPoint(x: clamp(mouse.x - frame.midX), y: clamp(frame.midY - mouse.y))
    }
}

struct ProbeView: NSViewRepresentable {
    let probe: WindowProbe

    final class Probing: NSView {
        var probe: WindowProbe?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { probe?.visible = false; return }
            NotificationCenter.default.addObserver(self, selector: #selector(update),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
            update()
        }
        @objc func update() {
            probe?.visible = window?.occlusionState.contains(.visible) ?? false
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Probing {
        let view = Probing()
        view.probe = probe
        probe.view = view
        return view
    }
    func updateNSView(_ view: Probing, context: Context) {}
}

public struct ByteMascotView: View {
    let state: ByteState
    /// Fixed animation time for stills; nil animates.
    var time: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.byteStill) private var still
    @State private var probe = WindowProbe()
    @State private var from: BytePose
    @State private var target: BytePose
    @State private var changedAt = Date.distantPast

    public init(state: ByteState, time: Double? = nil) {
        self.state = state
        self.time = time
        _from = State(initialValue: BytePose(state))
        _target = State(initialValue: BytePose(state))
    }

    public var body: some View {
        Group {
            if still || reduceMotion || time != nil {
                canvas(pose: BytePose(state), time: time ?? ByteArt.stillTime(state), look: CGPoint(x: -0.25, y: 0.15))
            } else {
                let busy = state == .chomping || state == .celebrating
                TimelineView(.animation(minimumInterval: busy ? 1 / 60 : 1 / 20, paused: !probe.visible)) { timeline in
                    canvas(pose: pose(at: timeline.date),
                           time: timeline.date.timeIntervalSinceReferenceDate,
                           look: probe.look())
                }
                .background(ProbeView(probe: probe))
                .onChange(of: state, initial: true) { _, new in
                    // Start the blend from whatever is on screen, even mid-transition.
                    let now = Date()
                    guard BytePose(new) != target else { return }
                    from = pose(at: now)
                    target = BytePose(new)
                    changedAt = now
                }
            }
        }
        .aspectRatio(ByteArt.aspect, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isImage)
    }

    private func pose(at date: Date) -> BytePose {
        from.mixed(with: target, ByteArt.blendProgress(since: changedAt, now: date))
    }

    private func canvas(pose: BytePose, time: Double, look: CGPoint) -> some View {
        Canvas { context, size in
            ByteArt.draw(context, size: size, pose: pose, time: time, look: look)
        }
    }

    private var accessibilityText: String {
        switch state {
        case .idle: "Byte, waiting for a prompt"
        case .chomping: "Byte is chomping tokens"
        case .celebrating: "Byte is celebrating a savings milestone"
        case .sleeping: "Byte is asleep, bypass is on"
        }
    }
}
