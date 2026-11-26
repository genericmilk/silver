import SwiftUI

/// A divider that resizes the pane it belongs to. The size is written through the binding
/// as the user drags, so whatever backs it (usually `@AppStorage`) keeps the last size.
/// Double-click restores the default.
struct ResizeHandle: View {
    var axis: Axis = .horizontal
    @Binding var size: Double
    let range: ClosedRange<Double>
    let defaultSize: Double
    /// True when dragging toward the leading or top edge should grow the pane.
    var growsTowardStart = false
    @Environment(Preferences.self) private var preferences
    @State private var hovering = false
    @GestureState private var dragStart: Double?

    private var horizontal: Bool { axis == .horizontal }
    private var active: Bool { hovering || dragStart != nil }

    var body: some View {
        Rectangle().fill(.separator)
            .frame(width: horizontal ? 1 : nil, height: horizontal ? nil : 1)
            .overlay {
                Capsule().fill(.tint)
                    .frame(width: horizontal ? (active ? 3 : 1) : nil, height: horizontal ? nil : (active ? 3 : 1))
                    .opacity(active ? 0.85 : 0)
                    .allowsHitTesting(false)
            }
            .overlay {
                Color.clear
                    .frame(width: horizontal ? 9 : nil, height: horizontal ? nil : 9)
                    .contentShape(Rectangle())
                    .pointerStyle(horizontal ? .columnResize : .rowResize)
                    .onContinuousHover { phase in
                        if case .active = phase { hovering = true } else { hovering = false }
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .updating($dragStart) { value, start, _ in
                            let origin = start ?? size
                            start = origin
                            let delta = Double(horizontal ? value.translation.width : value.translation.height)
                            let proposed = origin + (growsTowardStart ? -delta : delta)
                            let clamped = min(max(proposed, range.lowerBound), range.upperBound)
                            if abs(clamped - size) >= 0.5 { size = clamped }
                        })
                    .onTapGesture(count: 2) {
                        withAnimation(preferences.motion(.spring(duration: 0.35, bounce: 0.15))) {
                            size = min(max(defaultSize, range.lowerBound), range.upperBound)
                        }
                    }
                    .help("Drag to resize. Double-click to reset.")
            }
            .animation(preferences.motion(.easeOut(duration: 0.16)), value: active)
            .accessibilityHidden(true)
    }
}

/// A two-pane horizontal split whose leading width is saved under `autosave`
/// and restored every time the view appears.
struct ResizableSplit<Leading: View, Trailing: View>: View {
    @AppStorage private var width: Double
    private let defaultWidth: Double
    private let range: ClosedRange<Double>
    private let trailingMinWidth: Double
    private let leading: Leading
    private let trailing: Trailing

    init(autosave key: String, defaultWidth: Double, range: ClosedRange<Double>, trailingMinWidth: Double, @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        _width = AppStorage(wrappedValue: defaultWidth, key)
        self.defaultWidth = defaultWidth
        self.range = range
        self.trailingMinWidth = trailingMinWidth
        self.leading = leading()
        self.trailing = trailing()
    }

    @State private var availableWidth: Double?

    var body: some View {
        // The saved width is the user's preference; a narrow window only borrows from it.
        let upper = availableWidth.map { max(range.lowerBound, min(range.upperBound, $0 - trailingMinWidth - 1)) } ?? range.upperBound
        let limits = range.lowerBound...upper
        let current = min(max(width, limits.lowerBound), limits.upperBound)
        HStack(spacing: 0) {
            leading.frame(width: current)
            ResizeHandle(size: Binding(get: { current }, set: { width = $0 }), range: limits, defaultSize: defaultWidth)
            trailing.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { availableWidth = $0 }
    }
}
