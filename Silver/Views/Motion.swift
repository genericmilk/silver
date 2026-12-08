import AppKit
import QuartzCore
import SwiftUI

/// Moves the window into full screen once, when the view first lands in a window.
struct FullScreenOnOpen: NSViewRepresentable {
    let enabled: Bool
    func makeNSView(context: Context) -> TriggerView { TriggerView(enabled: enabled) }
    func updateNSView(_ view: TriggerView, context: Context) {}

    final class TriggerView: NSView {
        private let enabled: Bool
        private var fired = false
        init(enabled: Bool) {
            self.enabled = enabled
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard enabled, !fired, let window else { return }
            fired = true
            // Let the project finish its first layout before the window starts its transition.
            DispatchQueue.main.async { [weak window] in
                guard let window, window.isVisible, !window.styleMask.contains(.fullScreen) else { return }
                window.toggleFullScreen(nil)
            }
        }
    }
}

/// Takes the window out of full screen when it goes from showing a project to showing the
/// project library, so a window that launches or restores into the library is left alone.
struct ExitFullScreenOnLibrary: NSViewRepresentable {
    let showingLibrary: Bool
    let enabled: Bool
    func makeNSView(context: Context) -> TriggerView { TriggerView(showingLibrary: showingLibrary) }
    func updateNSView(_ view: TriggerView, context: Context) {
        defer { view.showingLibrary = showingLibrary }
        guard enabled, showingLibrary, !view.showingLibrary else { return }
        DispatchQueue.main.async { [weak window = view.window] in
            guard let window, window.styleMask.contains(.fullScreen) else { return }
            window.toggleFullScreen(nil)
        }
    }

    final class TriggerView: NSView {
        var showingLibrary: Bool
        init(showingLibrary: Bool) {
            self.showingLibrary = showingLibrary
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// A short Core Animation particle burst, fired each time `trigger` changes.
struct ParticleBurst: NSViewRepresentable {
    let trigger: Int
    let color: NSColor
    let enabled: Bool
    func makeNSView(context: Context) -> BurstView {
        let view = BurstView()
        view.lastTrigger = trigger
        return view
    }
    func updateNSView(_ view: BurstView, context: Context) {
        guard view.lastTrigger != trigger else { return }
        view.lastTrigger = trigger
        if enabled { view.burst(color: color) }
    }

    final class BurstView: NSView {
        var lastTrigger = 0
        private static let dot: CGImage? = {
            let size = 16
            guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: size, height: size))
            return context.makeImage()
        }()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func burst(color: NSColor) {
            guard let layer else { return }
            let emitter = CAEmitterLayer()
            emitter.frame = layer.bounds
            emitter.emitterPosition = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
            emitter.emitterShape = .rectangle
            emitter.emitterSize = CGSize(width: 60, height: 14)
            emitter.beginTime = CACurrentMediaTime()
            emitter.emitterCells = [cell(color: color, scale: 0.42), cell(color: color.blended(withFraction: 0.5, of: .white) ?? color, scale: 0.28)]
            layer.addSublayer(emitter)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { emitter.birthRate = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { emitter.removeFromSuperlayer() }
        }

        private func cell(color: NSColor, scale: CGFloat) -> CAEmitterCell {
            let cell = CAEmitterCell()
            cell.contents = Self.dot
            cell.color = color.cgColor
            cell.birthRate = 140
            cell.lifetime = 1.1
            cell.velocity = 130
            cell.velocityRange = 70
            cell.yAcceleration = -160
            cell.emissionLongitude = .pi / 2
            cell.emissionRange = .pi * 0.9
            cell.scale = scale
            cell.scaleRange = scale * 0.5
            cell.scaleSpeed = -scale * 0.6
            cell.alphaSpeed = -0.9
            return cell
        }
    }
}

/// Fades and lifts content into place the first time it appears.
private struct RevealOnAppear: ViewModifier {
    let delay: Double
    @Environment(Preferences.self) private var preferences
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .onAppear {
                guard !shown else { return }
                withAnimation(preferences.motion(.smooth(duration: 0.55).delay(delay))) { shown = true }
            }
    }
}

extension View {
    func revealOnAppear(delay: Double = 0) -> some View { modifier(RevealOnAppear(delay: delay)) }
}
