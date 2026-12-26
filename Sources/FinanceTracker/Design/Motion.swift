import AppKit
import SwiftUI

/// One motion vocabulary for the whole app. Every animation is a spring defined by physical
/// response (≈ period) and damping — no linear tweens, no fixed easing curves — so anything
/// interrupted mid-flight keeps its velocity and settles naturally.
enum Motion {
    /// Glass shapes morphing, panels opening. Near-critically damped: decisive, no wobble.
    static let morph = Animation.spring(response: 0.46, dampingFraction: 0.86)
    /// Direct manipulation feedback (hover lift, press). Fast with a hint of overshoot, like a real button.
    static let touch = Animation.spring(response: 0.26, dampingFraction: 0.66)
    /// Numbers rolling to a new value. Heavier mass, fully settled.
    static let settle = Animation.spring(response: 0.62, dampingFraction: 0.92)
    /// Content arriving in sequence: each item released a beat after the previous one.
    static func arrive(_ index: Int) -> Animation {
        .spring(response: 0.5, dampingFraction: 0.82).delay(Double(min(index, 12)) * 0.035)
    }

    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Respect Reduce Motion: springs become a short cross-fade.
    static func resolve(_ animation: Animation) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : animation
    }
}

@discardableResult
func withMotion<Result>(_ animation: Animation = Motion.morph, _ body: () throws -> Result) rethrows -> Result {
    try withAnimation(Motion.resolve(animation), body)
}

extension View {
    func motion<V: Equatable>(_ animation: Animation, value: V) -> some View {
        self.animation(Motion.resolve(animation), value: value)
    }
}

/// An underdamped harmonic oscillator kicked from rest: x(t) = A·e^(−ζω₀t)·sin(ω_d t).
/// Used for "no" (wrong recovery code, failed Touch ID) — the shape a real spring makes when flicked.
/// Animate `trigger` from n to n+1 with a linear timing curve; the physics lives in the curve itself.
nonisolated struct DampedShake: GeometryEffect {
    var trigger: CGFloat
    var amplitude: CGFloat = 12
    var decay: CGFloat = 4.2      // ζω₀
    var cycles: CGFloat = 3.5     // ω_d / 2π over the run

    var animatableData: CGFloat {
        get { trigger }
        set { trigger = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let t = trigger - floor(trigger)
        let x = amplitude * exp(-decay * t) * sin(t * .pi * 2 * cycles)
        return ProjectionTransform(CGAffineTransform(translationX: x, y: 0))
    }
}

extension View {
    func dampedShake(_ count: Int) -> some View {
        modifier(DampedShake(trigger: CGFloat(count)))
            .animation(Motion.reduceMotion ? nil : .linear(duration: 0.62), value: count)
    }

    /// Pointer hover lifts the view a hair toward you, on a touch spring.
    func hoverLift(scale: CGFloat = 1.015) -> some View {
        modifier(HoverLift(scale: scale))
    }
}

private struct HoverLift: ViewModifier {
    var scale: CGFloat
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering && !Motion.reduceMotion ? scale : 1)
            .animation(Motion.touch, value: hovering)
            .onHover { hovering = $0 }
    }
}
