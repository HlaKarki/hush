import AppKit
import HushCore

// A key that opens something many times a day should feel instant, so only surfaces the user sees now and then move.
@MainActor
enum Motion {
    struct Entry {
        let view: String
        let kind: String
        let duration: Double?
        let scale: Double?
        let reduced: Bool
        var offset: Double? = nil
        var count: Int? = nil
    }

    static let enterCurve = CAMediaTimingFunction(controlPoints: 0.19, 1, 0.22, 1)
    // A test instance sets this, so the user's own Reduce Motion setting can't change a test's result.
    static var override: Bool?
    static var reduced: Bool { override ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private(set) static var log: [Entry] = []

    // Model values stay put, so frames and hit tests read the view's final place while it grows in.
    // A nil scale only fades, for a small view like a sidebar row that a grow would make jitter.
    // A grow view scales inside the fading one, so the Peek's dim only fades while its card grows.
    static func enter(_ view: NSView, name: String, scale: CGFloat?, duration: CFTimeInterval, grow: NSView? = nil) {
        guard let layer = view.layer else { return }
        let reduced = reduced
        // A long fade with nothing moving feels as slow as the motion it replaces, so Reduce Motion also shortens it.
        let duration = capped(duration)
        let scale = reduced ? nil : scale
        // A view sized by constraints still has its old bounds until the next pass, so the scale's center would drift.
        if scale != nil { view.superview?.layoutSubtreeIfNeeded() }
        layer.removeAnimation(forKey: "hush.exit")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        var parts: [CAAnimation] = [fade]
        if let scale, let target = (grow ?? view).layer {
            let growth = CABasicAnimation(keyPath: "transform")
            growth.fromValue = NSValue(caTransform3D: CATransform3DConcat(centered(scale, in: target), target.transform))
            if target === layer {
                parts.append(growth)
            } else {
                growth.duration = duration
                growth.timingFunction = enterCurve
                target.add(growth, forKey: "hush.enter")
            }
        }
        let group = CAAnimationGroup()
        group.animations = parts
        group.duration = duration
        group.timingFunction = enterCurve
        layer.add(group, forKey: "hush.enter")
        record(Entry(view: name, kind: "enter", duration: duration, scale: scale.map(Double.init), reduced: reduced))
    }

    // macOS doesn't promise symbol effects follow Reduce Motion, so the check is ours.
    static func swap(_ view: NSImageView, to image: NSImage, name: String) {
        if reduced {
            view.image = image
        } else {
            view.setSymbolImage(image, contentTransition: .replace.magic(fallback: .replace.downUp))
        }
        record(Entry(view: name, kind: "replace", duration: nil, scale: nil, reduced: reduced))
    }

    static func exit(_ view: NSView, name: String, duration: CFTimeInterval, done: @escaping @MainActor () -> Void) {
        let duration = capped(duration)
        let from = view.layer.map { $0.presentation()?.opacity ?? $0.opacity } ?? 1
        view.alphaValue = 0
        if let layer = view.layer {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = 0
            fade.duration = duration
            fade.timingFunction = enterCurve
            layer.add(fade, forKey: "hush.exit")
        }
        record(Entry(view: name, kind: "exit", duration: duration, scale: nil, reduced: reduced))
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { MainActor.assumeIsolated { done() } }
    }

    // The frame is already where the view lands, so only its layer slides in from the left or out to it.
    // A slide that turns around starts where the last one was and takes only its share of the time, so it never jumps.
    // done runs only if no later slide or halt replaced this one, since a stale done would hide a sidebar that came back.
    static func slide(_ view: NSView, name: String, out: Bool, distance: CGFloat, duration: CFTimeInterval,
                      done: @escaping @MainActor () -> Void = {}) {
        guard let layer = view.layer, distance > 0 else { return done() }
        let reduced = reduced
        let sliding = layer.animation(forKey: "hush.slide") != nil
        let animation: CABasicAnimation
        var share: CGFloat = 1
        if reduced {
            let from = sliding ? CGFloat(layer.presentation()?.opacity ?? 1) : out ? 1 : 0
            share = out ? from : 1 - from
            animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = from
            animation.toValue = out ? 0 : 1
        } else {
            let at = sliding ? (layer.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0) : out ? 0 : -distance
            share = abs((out ? -distance : 0) - at) / distance
            animation = CABasicAnimation(keyPath: "transform.translation.x")
            animation.fromValue = at
            animation.toValue = out ? -distance : 0
        }
        let duration = capped(duration) * min(max(share, 0.2), 1)
        animation.duration = duration
        animation.timingFunction = enterCurve
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        slides += 1
        let slide = slides
        layer.setValue(slide, forKey: "hush.slide")
        layer.add(animation, forKey: "hush.slide")
        record(Entry(view: name, kind: out ? "slideOut" : "slideIn", duration: duration, scale: nil, reduced: reduced))
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            MainActor.assumeIsolated {
                guard layer.value(forKey: "hush.slide") as? Int == slide else { return }
                done()
                halt(view)
            }
        }
    }

    // A page turn moves a whole view's width, so it starts fast and settles long, like a sheet.
    static let pageCurve = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)

    // A picture of a view as it rests, for a page turn that needs the old content after the views change.
    // A strip pinned to the clip's top stays out of the picture, so the picture can slide while the strip holds still.
    private static func rect(of view: NSView, below top: CGFloat) -> NSRect {
        var rect = view.bounds
        rect.size.height = max(rect.height - top, 0)
        if view.isFlipped { rect.origin.y += top }
        return rect
    }

    static func picture(of view: NSView, below top: CGFloat = 0) -> CALayer? {
        guard let layer = view.layer, let scale = view.window?.backingScaleFactor else { return nil }
        layer.sublayers?.filter { $0.name == "hush.page" }.forEach { $0.removeFromSuperlayer() }
        let rect = rect(of: view, below: top)
        guard let image = drawing(of: view, in: rect) else { return nil }
        let picture = CALayer()
        picture.name = "hush.page"
        picture.frame = view.convertToLayer(rect)
        let shown = CALayer()
        shown.contents = image
        shown.contentsScale = scale
        shown.frame = picture.bounds
        picture.addSublayer(shown)
        return picture
    }

    // The picture's image, upright, which debug.capture also draws a held swipe's list from.
    static func drawing(of view: NSView, in rect: NSRect) -> CGImage? {
        guard rect.width >= 1, rect.height >= 1, let drawn = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        // cacheDisplay draws each layer's fill and border too, so a pass that paints them here would double every fill.
        view.cacheDisplay(in: rect, to: drawn)
        return drawn.cgImage
    }

    // A Space's list swaps in place, so the old list's picture slides out one way while the new list slides in from the other, as in Arc.
    static func page(_ view: NSView, in clip: NSView, leaving picture: CALayer?, forward: Bool, name: String, duration: CFTimeInterval,
                     holding held: NSView? = nil) {
        guard let layer = view.layer, let host = clip.layer else { return }
        let reduced = reduced
        let duration = capped(duration)
        let offset = (forward ? 1 : -1) * clip.bounds.width
        var left = 0
        var holds = 0
        if reduced {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.duration = duration
            fade.timingFunction = enterCurve
            layer.add(fade, forKey: "hush.page")
        } else {
            host.masksToBounds = true
            let enter = CABasicAnimation(keyPath: "transform.translation.x")
            enter.fromValue = offset
            enter.toValue = 0
            enter.duration = duration
            enter.timingFunction = pageCurve
            layer.add(enter, forKey: "hush.page")
            // The held view rides inside the sliding one, so the opposite slide keeps it where it is.
            if let held = held?.layer, held.superlayer != nil, !held.isHidden {
                let hold = CABasicAnimation(keyPath: "transform.translation.x")
                hold.fromValue = -offset
                hold.toValue = 0
                hold.duration = duration
                hold.timingFunction = pageCurve
                held.add(hold, forKey: "hush.hold")
                holds = 1
            }
            if let picture {
                lay(picture, in: clip)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                // debug.capture draws resting positions, so the picture rests where its slide ends.
                picture.transform = CATransform3DMakeTranslation(-offset, 0, 0)
                CATransaction.commit()
                let leave = CABasicAnimation(keyPath: "transform.translation.x")
                leave.fromValue = 0
                leave.toValue = -offset
                leave.duration = duration
                leave.timingFunction = pageCurve
                CATransaction.begin()
                CATransaction.setCompletionBlock { picture.removeFromSuperlayer() }
                picture.add(leave, forKey: "hush.page")
                CATransaction.commit()
                left = 1
            }
        }
        record(Entry(view: name, kind: "page", duration: duration, scale: nil, reduced: reduced,
                     offset: reduced ? nil : Double(offset), count: reduced ? nil : left))
        if holds > 0 { record(Entry(view: name, kind: "hold", duration: duration, scale: nil, reduced: false, offset: Double(-offset))) }
    }

    // A page turn still running when the fingers land would fight them, so it ends where it was going.
    static func stopPage(_ view: NSView, in clip: NSView, holding held: NSView) {
        view.layer?.removeAnimation(forKey: "hush.page")
        held.layer?.removeAnimation(forKey: "hush.hold")
        clip.layer?.sublayers?.filter { $0.name == "hush.page" }.forEach { $0.removeFromSuperlayer() }
    }

    // The clip may have scrolled since the picture was taken, so the picture goes back under whatever it left out at the top.
    static func lay(_ picture: CALayer, in clip: NSView) {
        guard let host = clip.layer else { return }
        host.masksToBounds = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = clip.convertToLayer(rect(of: clip, below: clip.bounds.height - picture.bounds.height))
        if picture.superlayer !== host { host.addSublayer(picture) }
        CATransaction.commit()
    }

    // Core Animation keeps an image upright under flipped geometry, so only a transform with a negative y scale turns a picture over.
    static func upright(_ picture: CALayer) -> Bool {
        [picture, picture.sublayers?.first].compactMap { $0 }.filter { $0.transform.m22 < 0 }.count % 2 == 0
    }

    // AppKit owns a view layer's model values, so the fingers hold each layer at its offset with an animation that never ends.
    static func hold(_ layer: CALayer, at x: CGFloat) {
        let hold = CABasicAnimation(keyPath: "transform.translation.x")
        hold.fromValue = x
        hold.toValue = x
        hold.duration = 1
        hold.fillMode = .both
        hold.isRemovedOnCompletion = false
        layer.add(hold, forKey: "hush.track")
    }

    static func held(_ layer: CALayer) -> CGFloat? {
        guard let held = layer.animation(forKey: "hush.track") as? CABasicAnimation else { return nil }
        // A hold has no presentation value until Core Animation commits it, so a fresh hold reads its own value.
        if held is CASpringAnimation { return layer.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat }
        return held.toValue as? CGFloat
    }

    static func release(_ layer: CALayer) { layer.removeAnimation(forKey: "hush.track") }

    static let settleResponse: CFTimeInterval = 0.3

    // The spring starts at the fingers' speed in distances per second, so the list carries on the way the fingers were going.
    static func settle(_ layer: CALayer, from: CGFloat, to: CGFloat, velocity: Double) {
        let spring = CASpringAnimation(perceptualDuration: settleResponse, bounce: 0)
        spring.keyPath = "transform.translation.x"
        spring.fromValue = from
        spring.toValue = to
        spring.initialVelocity = velocity
        spring.duration = spring.settlingDuration
        spring.fillMode = .both
        spring.isRemovedOnCompletion = false
        layer.add(spring, forKey: "hush.track")
    }

    static func respring(_ layer: CALayer, from: CGColor, to: CGColor, velocity: Double, name: String?) {
        let spring = CASpringAnimation(perceptualDuration: settleResponse, bounce: 0)
        spring.keyPath = "backgroundColor"
        spring.fromValue = from
        spring.toValue = to
        spring.initialVelocity = velocity
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "hush.recolor")
        if let name { record(Entry(view: name, kind: "spring", duration: settleResponse, scale: nil, reduced: false)) }
    }

    static func noteSwipe(_ kind: String, offset: Double? = nil) {
        record(Entry(view: "spaceList", kind: kind, duration: kind == "track" ? nil : settleResponse, scale: nil, reduced: false, offset: offset))
    }

    static func frames(name: String, duration: CFTimeInterval, _ change: (_ animated: Bool) -> Void) {
        let reduced = reduced
        if reduced {
            change(false)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                change(true)
            }
        }
        record(Entry(view: name, kind: "move", duration: reduced ? nil : duration, scale: nil, reduced: reduced))
    }

    // The model frames are already final, so only the layers travel from where they showed and hit tests read the new place.
    static func glide(_ moves: [(view: NSView, from: CGPoint)], name: String, duration: CFTimeInterval) {
        guard !moves.isEmpty else { return }
        let reduced = reduced
        if !reduced {
            for (view, from) in moves {
                guard let layer = view.layer else { continue }
                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = NSValue(point: from)
                move.toValue = NSValue(point: layer.position)
                move.duration = duration
                move.timingFunction = enterCurve
                layer.add(move, forKey: "hush.glide")
            }
        }
        record(Entry(view: name, kind: "glide", duration: reduced ? nil : duration, scale: nil, reduced: reduced))
    }

    // The model frame is already final, so only the layer grows or shrinks from the size it showed, with its top left corner held.
    static func stretch(_ view: NSView, from size: CGSize, name: String, duration: CFTimeInterval) {
        let reduced = reduced
        record(Entry(view: name, kind: "stretch", duration: reduced ? nil : duration, scale: nil, reduced: reduced))
        guard !reduced, let layer = view.layer else { return }
        let grow = CABasicAnimation(keyPath: "bounds.size")
        grow.fromValue = NSValue(size: size)
        grow.toValue = NSValue(size: layer.bounds.size)
        grow.duration = duration
        grow.timingFunction = enterCurve
        layer.add(grow, forKey: "hush.stretch")
    }

    // The model frame is already final, so the layer starts drawn over rect and grows back while hit tests read the new place.
    static func morph(_ view: NSView, from rect: NSRect, name: String, duration: CFTimeInterval) {
        let reduced = reduced
        record(Entry(view: name, kind: "morph", duration: reduced ? nil : duration, scale: nil, reduced: reduced))
        let frame = view.frame
        guard !reduced, let layer = view.layer, frame.width > 0, frame.height > 0 else { return }
        let x = (0.5 - layer.anchorPoint.x) * layer.bounds.width
        let y = (0.5 - layer.anchorPoint.y) * layer.bounds.height
        let scale = CATransform3DMakeScale(rect.width / frame.width, rect.height / frame.height, 1)
        let start = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-x, -y, 0), scale),
                                        CATransform3DMakeTranslation(x + rect.midX - frame.midX, y + rect.midY - frame.midY, 0))
        let growth = CABasicAnimation(keyPath: "transform")
        growth.fromValue = NSValue(caTransform3D: CATransform3DConcat(start, layer.transform))
        growth.toValue = NSValue(caTransform3D: layer.transform)
        growth.duration = duration
        growth.timingFunction = enterCurve
        layer.add(growth, forKey: "hush.morph")
    }

    // Rows already gone from the model leave top first, so the user sees where they went while the change itself doesn't wait.
    static func sweep(_ views: [NSView], name: String, distance: CGFloat, duration: CFTimeInterval,
                      done: @escaping @MainActor () -> Void) {
        let reduced = reduced
        let duration = capped(duration)
        let stagger: CFTimeInterval = reduced ? 0 : 0.03
        for (index, view) in views.enumerated() {
            guard let layer = view.layer else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            var parts: [CAAnimation] = [fade]
            if !reduced {
                let move = CABasicAnimation(keyPath: "transform.translation.x")
                move.fromValue = 0
                move.toValue = -distance
                parts.append(move)
            }
            let group = CAAnimationGroup()
            group.animations = parts
            group.duration = duration
            group.timingFunction = enterCurve
            group.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + Double(min(index, 6)) * stagger
            group.fillMode = .both
            group.isRemovedOnCompletion = false
            layer.add(group, forKey: "hush.sweep")
        }
        record(Entry(view: name, kind: "sweep", duration: duration, scale: nil, reduced: reduced,
                     offset: reduced ? nil : Double(-distance), count: views.count))
        let total = duration + Double(min(max(views.count - 1, 0), 6)) * stagger
        DispatchQueue.main.asyncAfter(deadline: .now() + total) { MainActor.assumeIsolated { done() } }
    }

    // The rows under a closed row glide up over its place, so it folds away from the bottom with its top held while it fades.
    static func collapse(_ views: [NSView], name: String, duration: CFTimeInterval, done: @escaping @MainActor () -> Void) {
        let reduced = reduced
        let duration = capped(duration)
        for view in views {
            guard let layer = view.layer else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            var parts: [CAAnimation] = [fade]
            if !reduced {
                layer.masksToBounds = true
                let fold = CABasicAnimation(keyPath: "bounds.size.height")
                fold.fromValue = layer.bounds.height
                fold.toValue = 0
                parts.append(fold)
            }
            let group = CAAnimationGroup()
            group.animations = parts
            group.duration = duration
            group.timingFunction = enterCurve
            group.fillMode = .forwards
            group.isRemovedOnCompletion = false
            layer.add(group, forKey: "hush.collapse")
        }
        record(Entry(view: name, kind: "collapse", duration: duration, scale: nil, reduced: reduced, count: views.count))
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { MainActor.assumeIsolated { done() } }
    }

    // A color change moves nothing, so Reduce Motion keeps it and only shortens it like every fade.
    static func capped(_ duration: CFTimeInterval) -> CFTimeInterval { reduced ? min(duration, 0.1) : duration }

    // A nil name blends without a log entry, for a layer that follows another one's blend.
    static func recolor(_ layer: CALayer, from: CGColor, to: CGColor, name: String?, duration: CFTimeInterval) {
        let duration = capped(duration)
        let blend = CABasicAnimation(keyPath: "backgroundColor")
        blend.fromValue = from
        blend.toValue = to
        blend.duration = duration
        blend.timingFunction = enterCurve
        layer.add(blend, forKey: "hush.recolor")
        if let name { record(Entry(view: name, kind: "recolor", duration: duration, scale: nil, reduced: reduced)) }
    }

    // A cross-fade dips everything in the layer, so it's for views that only draw, and the count logs any child caught in it.
    static func redraw(_ views: [NSView], name: String, duration: CFTimeInterval) {
        let duration = capped(duration)
        for view in views {
            let swap = CATransition()
            swap.type = .fade
            swap.duration = duration
            swap.timingFunction = enterCurve
            view.layer?.add(swap, forKey: "hush.recolor")
        }
        record(Entry(view: name, kind: "blend", duration: duration, scale: nil, reduced: reduced, count: views.reduce(0) { $0 + $1.subviews.count }))
    }

    // A scroll moves content that stays on screen, so it eases in and out instead of using the entrance curve.
    // The returned call stops the scroll where it is, and done never runs after it.
    static func scroll(_ clip: NSClipView, to point: NSPoint, name: String, duration: CFTimeInterval,
                       done: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
        let reduced = reduced
        record(Entry(view: name, kind: "scroll", duration: reduced ? nil : duration, scale: nil, reduced: reduced))
        guard !reduced else {
            clip.setBoundsOrigin(point)
            (clip.superview as? NSScrollView)?.reflectScrolledClipView(clip)
            done()
            return {}
        }
        var over = false
        func finish(_ kind: String) {
            over = true
            record(Entry(view: name, kind: kind, duration: nil, scale: nil, reduced: false))
        }
        func jump(to point: NSPoint) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                clip.animator().setBoundsOrigin(point)
            }
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.645, 0.045, 0.355, 1)
            clip.animator().setBoundsOrigin(point)
        } completionHandler: {
            MainActor.assumeIsolated {
                guard !over else { return }
                finish("land")
                (clip.superview as? NSScrollView)?.reflectScrolledClipView(clip)
                done()
            }
        }
        // AppKit scrolls on the screen's frames and none come with the display asleep, so an instant scroll takes over once the time is up.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.1) {
            MainActor.assumeIsolated {
                guard !over else { return }
                jump(to: point)
            }
        }
        return {
            guard !over else { return }
            finish("stop")
            jump(to: clip.bounds.origin)
        }
    }

    static func halt(_ view: NSView) {
        view.layer?.removeAnimation(forKey: "hush.slide")
        view.layer?.setValue(nil, forKey: "hush.slide")
    }

    static func sliding(_ view: NSView) -> Bool { view.layer?.animation(forKey: "hush.slide") != nil }

    private static var slides = 0

    // A layer-backed view's anchor sits at its corner, so the scale moves to the center and back around it.
    private static func centered(_ scale: CGFloat, in layer: CALayer) -> CATransform3D {
        let x = (0.5 - layer.anchorPoint.x) * layer.bounds.width
        let y = (0.5 - layer.anchorPoint.y) * layer.bounds.height
        let toCenter = CATransform3DMakeTranslation(-x, -y, 0)
        let back = CATransform3DMakeTranslation(x, y, 0)
        return CATransform3DConcat(CATransform3DConcat(toCenter, CATransform3DMakeScale(scale, scale, 1)), back)
    }

    static func clearLog() { log.removeAll() }

    private static func record(_ entry: Entry) {
        log.append(entry)
        if log.count > 20 { log.removeFirst(log.count - 20) }
    }
}

extension Motion {
    // A docked sidebar or panel resizes the page as it moves, so Dock steps real frames where the rest of Motion moves only layers.
    @MainActor
    final class Dock: NSObject {
        private let name: String
        private weak var host: NSView?
        private(set) var shown: Double
        // How many frames the move in hand, or the last one, has stepped, for a test.
        private(set) var steps = 0
        private var run: DockMotion.Run?
        private var link: CADisplayLink?
        private var timer: Timer?
        var onStep: (Double) -> Void = { _ in }
        var onEnd: () -> Void = {}

        init(name: String, host: NSView, shown: Double) {
            self.name = name
            self.host = host
            self.shown = shown
        }

        var running: Bool { run != nil }
        // debug.motion stops this layer's clock, so a scenario reads a move mid-way.
        private var clock: CALayer? { host?.window?.contentView?.layer }
        private var now: Double { clock?.convertTime(CACurrentMediaTime(), from: nil) ?? CACurrentMediaTime() }

        // A move that starts mid-way goes on from the share that shows.
        func move(to target: Double, full: Double) {
            stop()
            let run = DockMotion.Run(from: shown, to: target, start: now, full: full)
            Motion.record(Entry(view: name, kind: target > shown ? "show" : "hide", duration: run.duration, scale: nil, reduced: false,
                                offset: shown))
            self.run = run
            steps = 0
            // A view's own display link never fires in a window that is on no screen, so the link comes from a screen.
            link = (host?.window?.screen ?? NSScreen.main)?.displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
            wait(run.duration)
            tick()
        }

        // The resting place changes with no move, so nothing is told.
        func set(_ shown: Double) {
            stop()
            self.shown = shown
        }

        func land(unlessFrozen: Bool = false) {
            guard let run, !(unlessFrozen && clock?.speed == 0) else { return }
            stop()
            shown = run.to
            onStep(shown)
            onEnd()
        }

        func step() { tick() }

        @objc private func tick() {
            guard let run else { return }
            guard host?.window != nil else { return land() }
            let time = now
            shown = run.shown(at: time)
            steps += 1
            onStep(shown)
            guard run.ended(at: time) else { return }
            stop()
            onEnd()
        }

        // No tick comes with the display asleep, so one timer steps the move once its time is over and waits again while a test holds the clock.
        private func wait(_ time: Double) {
            let made = Timer(timeInterval: time + 0.1, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let run = self.run else { return }
                    self.tick()
                    if self.run != nil { self.wait(max(0, run.duration - (self.now - run.start))) }
                }
            }
            RunLoop.main.add(made, forMode: .common)
            timer = made
        }

        private func stop() {
            link?.invalidate()
            link = nil
            timer?.invalidate()
            timer = nil
            run = nil
        }
    }
}
