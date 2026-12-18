import SwiftUI

/// Soft bodies that float around a resting place. Moving the pointer stirs them, and they settle again.
@MainActor
final class CrumbPhysics {
    struct Body {
        let crumb: Crumb
        var home: CGPoint
        var radius: Double
        let homeTurn: Double
        var position: CGPoint
        var velocity = CGVector.zero
        var turn: Double
        var spin = 0.0
        /// Size on screen compared to the real size. Springs, so growing has a little give.
        var growth = 0.0
        var growthSpeed = 0.0
        var brightness = 1.0
        var isLeaving = false

        var reach: Double { radius * max(growth, 0) }
    }

    private(set) var bodies: [Body] = []
    private(set) var hovered: Crumb?
    private(set) var isResting = true
    /// In pile coordinates. Nil when the pointer is elsewhere.
    private(set) var pointer: CGPoint?
    var highlighted: Tool? { didSet { if highlighted != oldValue { isResting = false } } }
    private var stir = CGVector.zero
    private var last: Date?
    private var pointerMoved: Date?

    /// Crumbs that stay glide to their new place, new ones grow in, and cleared ones shrink away.
    func update(_ pile: Pile, animated: Bool) {
        let isFirst = bodies.isEmpty
        var old = Dictionary(uniqueKeysWithValues: bodies.map { ($0.crumb.id, $0) })
        var next: [Body] = pile.crumbs.map { placed in
            let home = CGPoint(x: placed.x, y: placed.y)
            let turn = placed.turn
            var body = Body(crumb: placed.crumb, home: home, radius: placed.radius, homeTurn: turn, position: home, turn: turn)
            if let before = old.removeValue(forKey: placed.crumb.id) {
                body.position = before.position
                body.velocity = before.velocity
                body.growth = before.growth * before.radius / placed.radius
            } else if isFirst {
                // Spill out from the middle.
                body.position = CGPoint(x: pile.middle.x + (home.x - pile.middle.x) * 0.35, y: pile.middle.y + (home.y - pile.middle.y) * 0.35)
            }
            return body
        }
        for var body in old.values {
            body.isLeaving = true
            next.append(body)
        }
        bodies = next
        isResting = false
        if !animated { settle() }
    }

    func movePointer(to point: CGPoint?, at now: Date = .now) {
        defer { pointer = point; pointerMoved = point == nil ? nil : now; isResting = false }
        guard let point, let pointer, let pointerMoved else { return }
        let elapsed = max(now.timeIntervalSince(pointerMoved), 1 / 240)
        guard elapsed < 0.1 else { return }
        let speed = CGVector(dx: (point.x - pointer.x) / elapsed, dy: (point.y - pointer.y) / elapsed)
        let limit = min(1, 1_400 / max(hypot(speed.dx, speed.dy), 1))
        stir = CGVector(dx: speed.dx * limit, dy: speed.dy * limit)
    }

    func step(to now: Date) {
        let elapsed = min(now.timeIntervalSince(last ?? now.addingTimeInterval(-1 / 60)), 1 / 30)
        last = now
        guard !isResting, elapsed > 0 else { return }
        for _ in 0..<2 { advance(elapsed / 2) }

        bodies.removeAll { $0.isLeaving && $0.growth < 0.03 }
        isResting = hypot(stir.dx, stir.dy) < 1 && bodies.allSatisfy { body in
            hypot(body.velocity.dx, body.velocity.dy) < 0.6 && abs(body.growthSpeed) < 0.01 && abs(body.spin) < 0.01
                && abs(body.brightness - brightness(for: body)) < 0.01 && !body.isLeaving
        }
        if isResting { last = nil }
    }

    /// Puts everything in its place at once, for Reduce Motion.
    func settle() {
        bodies.removeAll(where: \.isLeaving)
        hovered = pointer.flatMap { body(at: $0)?.crumb }
        for index in bodies.indices {
            bodies[index].position = bodies[index].home
            bodies[index].velocity = .zero
            bodies[index].turn = bodies[index].homeTurn
            bodies[index].growth = 1
            bodies[index].brightness = brightness(for: bodies[index])
        }
        stir = .zero
        isResting = true
    }

    func body(at point: CGPoint) -> Body? {
        bodies.first { !$0.isLeaving && hypot($0.position.x - point.x, $0.position.y - point.y) <= $0.reach + 3 }
    }

    private func brightness(for body: Body) -> Double {
        if let hovered { return hovered == body.crumb ? 1 : 0.55 }
        if let highlighted { return highlighted == body.crumb.tool ? 1 : 0.25 }
        return 1
    }

    private func advance(_ dt: Double) {
        hovered = pointer.flatMap { body(at: $0)?.crumb }

        for index in bodies.indices {
            var body = bodies[index]
            // Small crumbs are light and quick, big ones take their time.
            let lightness = 1 - 0.45 * min(body.radius / 100, 1)
            let pull = 110 * lightness
            let drag = 2 * pull.squareRoot() * 0.5
            var force = CGVector(dx: (body.home.x - body.position.x) * pull - body.velocity.dx * drag,
                                 dy: (body.home.y - body.position.y) * pull - body.velocity.dy * drag)
            if let pointer {
                let distance = max(0, hypot(body.position.x - pointer.x, body.position.y - pointer.y) - body.radius)
                let closeness = exp(-distance * distance / 2_600)
                force.dx += stir.dx * closeness * 5 * lightness
                force.dy += stir.dy * closeness * 5 * lightness
            }
            body.velocity.dx += force.dx * dt
            body.velocity.dy += force.dy * dt
            body.position.x += body.velocity.dx * dt
            body.position.y += body.velocity.dy * dt

            // Roll a little with the movement, then turn back.
            body.spin += ((body.homeTurn - body.turn) * 60 - body.spin * 8 + body.velocity.dx / max(body.radius, 12) * 6) * dt
            body.turn += body.spin * dt

            let target = body.isLeaving ? 0 : hovered == body.crumb ? 1.08 : 1
            body.growthSpeed += ((target - body.growth) * 170 - body.growthSpeed * 15) * dt
            body.growth += body.growthSpeed * dt
            body.brightness += (brightness(for: body) - body.brightness) * min(1, dt * 12)
            bodies[index] = body
        }
        let fade = exp(-dt * 14)
        stir = CGVector(dx: stir.dx * fade, dy: stir.dy * fade)
        separate()
    }

    /// Keeps crumbs from overlapping, so a push travels through the pile.
    private func separate() {
        guard bodies.count > 1 else { return }
        for i in 0..<(bodies.count - 1) {
            for j in (i + 1)..<bodies.count {
                let dx = bodies[j].position.x - bodies[i].position.x, dy = bodies[j].position.y - bodies[i].position.y
                let space = bodies[i].reach + bodies[j].reach + 3
                let squared = dx * dx + dy * dy
                guard squared < space * space, squared > 0.0001 else { continue }
                let distance = squared.squareRoot()
                let (nx, ny) = (dx / distance, dy / distance)
                let (mi, mj) = (bodies[i].radius * bodies[i].radius, bodies[j].radius * bodies[j].radius)
                let (si, sj) = (mj / (mi + mj), mi / (mi + mj))
                let overlap = (space - distance) * 0.5
                bodies[i].position.x -= nx * overlap * si; bodies[i].position.y -= ny * overlap * si
                bodies[j].position.x += nx * overlap * sj; bodies[j].position.y += ny * overlap * sj
                let closing = (bodies[j].velocity.dx - bodies[i].velocity.dx) * nx + (bodies[j].velocity.dy - bodies[i].velocity.dy) * ny
                guard closing < 0 else { continue }
                bodies[i].velocity.dx += nx * closing * si; bodies[i].velocity.dy += ny * closing * si
                bodies[j].velocity.dx -= nx * closing * sj; bodies[j].velocity.dy -= ny * closing * sj
            }
        }
    }
}

struct CrumbField: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let physics: CrumbPhysics
    let pile: Pile
    let highlighted: Tool?
    @Binding var hovered: Crumb?
    let open: (Crumb) -> Void
    @State private var isMoving = true

    var body: some View {
        GeometryReader { geometry in
            let scale = pile.scale(toFit: geometry.size)
            // Stops asking for frames as soon as everything is still.
            TimelineView(.animation(paused: !isMoving)) { timeline in
                Canvas { context, size in
                    for body in physics.bodies { draw(body, in: &context, size: size, scale: scale) }
                }
                // Room to overshoot without being cut off. The middle stays where it was.
                .padding(-Layout.margin)
                .onChange(of: timeline.date, initial: true) { _, now in
                    physics.step(to: now)
                    if hovered != physics.hovered { hovered = physics.hovered }
                    if physics.isResting { isMoving = false }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase { physics.movePointer(to: inPile(point, geometry.size, scale)) } else { physics.movePointer(to: nil) }
                wake()
            }
            .onTapGesture { point in
                if let body = physics.body(at: inPile(point, geometry.size, scale)) { open(body.crumb) }
            }
        }
        .onChange(of: pile.crumbs.map(\.id), initial: true) {
            let isSame = Set(physics.bodies.map(\.crumb.id)) == Set(pile.crumbs.map(\.id))
            physics.movePointer(to: nil)
            physics.update(pile, animated: !reduceMotion && !isSame)
            wake()
        }
        .onChange(of: highlighted) { physics.highlighted = highlighted; wake() }
        .onDisappear { physics.highlighted = nil; physics.movePointer(to: nil) }
    }

    private func wake() {
        if reduceMotion {
            physics.settle()
            hovered = physics.hovered
        }
        isMoving = true
    }

    private func inPile(_ point: CGPoint, _ size: CGSize, _ scale: Double) -> CGPoint {
        CGPoint(x: (point.x - size.width / 2) / scale + pile.middle.x, y: (point.y - size.height / 2) / scale + pile.middle.y)
    }

    private func draw(_ body: CrumbPhysics.Body, in context: inout GraphicsContext, size: CGSize, scale: Double) {
        let radius = body.reach * scale
        guard radius > 0.3 else { return }
        var context = context
        context.translateBy(x: size.width / 2 + (body.position.x - pile.middle.x) * scale,
                            y: size.height / 2 + (body.position.y - pile.middle.y) * scale)
        context.opacity = body.brightness

        // Stretch along the direction of travel and thin out across it, like something soft.
        let speed = hypot(body.velocity.dx, body.velocity.dy)
        let stretch = 1 + min(speed / 1_500, 0.16)
        let heading = atan2(body.velocity.dy, body.velocity.dx)
        let shape = CrumbShape(turn: body.turn - heading).path(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
            .applying(CGAffineTransform(rotationAngle: heading).scaledBy(x: stretch, y: 1 / stretch))
        context.fill(shape, with: .color(Color.ink.opacity(body.crumb.isSafe ? 0.94 : 0.2)))

        guard body.radius * scale > 28, body.growth > 0.8 else { return }
        let color = body.crumb.isSafe ? Color.canvas : Color.ink
        let width = radius * 1.4
        func resolve(_ text: String, _ weight: Font.Weight, _ opacity: Double) -> GraphicsContext.ResolvedText {
            context.resolve(Text(text).font(.system(size: 11, weight: weight)).foregroundStyle(color.opacity(opacity)))
        }
        var lines = [body.crumb.title]
        // Canvas wraps to the left, so a long name is split into two centred lines here.
        if resolve(lines[0], .medium, 1).measure(in: CGSize(width: 1_000, height: 14)).width > width {
            let words = lines[0].split(separator: " ")
            if words.count > 1 {
                let half = (words.count + 1) / 2
                lines = [words[..<half].joined(separator: " "), words[half...].joined(separator: " ")]
            }
        }
        let texts = lines.map { resolve($0, .medium, 1) } + [resolve(Format.bytes(body.crumb.size), .regular, 0.65)]
        let height = 14.0
        for (index, text) in texts.enumerated() {
            let lineWidth = min(text.measure(in: CGSize(width: width, height: height)).width, width)
            let y = (Double(index) - Double(texts.count) / 2) * height
            context.draw(text, in: CGRect(x: -lineWidth / 2, y: y, width: lineWidth, height: height))
        }
    }
}
