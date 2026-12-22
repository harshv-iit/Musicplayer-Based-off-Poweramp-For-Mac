//
//  TrackpadSwipeRepresentable.swift
//  PowerampMac
//

import AppKit
import SwiftUI

/// Captures macOS two-finger trackpad scroll and pinch-to-zoom gestures cleanly
/// without blocking mouse clicks, hover states, or SwiftUI buttons underneath.
struct TrackpadSwipeRepresentable: NSViewRepresentable {
    var onHorizontalChanged: ((CGFloat) -> Void)?
    var onHorizontalEnded: ((CGFloat, CGFloat) -> Void)?
    var onVerticalChanged: ((CGFloat) -> Void)?
    var onVerticalEnded: ((CGFloat, CGFloat) -> Void)?
    /// Receives incremental magnification delta from `NSEvent.magnification` (e.g. +0.02 / -0.02)
    var onMagnifyChanged: ((CGFloat) -> Void)?
    var onMagnifyEnded: (() -> Void)?

    func makeNSView(context: Context) -> TrackpadSwipeNSView {
        let view = TrackpadSwipeNSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.autoresizingMask = [.width, .height]
        syncCallbacks(on: view)
        return view
    }

    func updateNSView(_ nsView: TrackpadSwipeNSView, context: Context) {
        syncCallbacks(on: nsView)
    }

    private func syncCallbacks(on view: TrackpadSwipeNSView) {
        view.onHorizontalChanged = onHorizontalChanged
        view.onHorizontalEnded = onHorizontalEnded
        view.onVerticalChanged = onVerticalChanged
        view.onVerticalEnded = onVerticalEnded
        view.onMagnifyChanged = onMagnifyChanged
        view.onMagnifyEnded = onMagnifyEnded
    }
}

final class TrackpadSwipeNSView: NSView {
    var onHorizontalChanged: ((CGFloat) -> Void)?
    var onHorizontalEnded: ((CGFloat, CGFloat) -> Void)?
    var onVerticalChanged: ((CGFloat) -> Void)?
    var onVerticalEnded: ((CGFloat, CGFloat) -> Void)?
    var onMagnifyChanged: ((CGFloat) -> Void)?
    var onMagnifyEnded: (() -> Void)?

    private enum AxisLock {
        case none
        case horizontal
        case vertical
    }

    private var axisLock: AxisLock = .none
    private var accumulatedX: CGFloat = 0
    private var accumulatedY: CGFloat = 0
    private var lastDeltaX: CGFloat = 0
    private var lastDeltaY: CGFloat = 0
    private var isMagnifying = false
    private var eventMonitor: Any?

    override var acceptsFirstResponder: Bool { false }

    /// Never intercept mouse clicks, hovers, or SwiftUI buttons.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else {
            removeMonitor()
        }
    }

    deinit {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
    }

    private func installMonitorIfNeeded() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .scrollWheel:
                return self.handleScrollEvent(event)
            case .magnify:
                return self.handleMagnifyEvent(event)
            default:
                return event
            }
        }
    }

    private func removeMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    private func isPointerInsideView(_ event: NSEvent) -> Bool {
        guard let win = self.window,
              event.window === win,
              !self.isHiddenOrHasHiddenAncestor else {
            return false
        }
        let localPoint = convert(event.locationInWindow, from: nil)
        return bounds.contains(localPoint)
    }

    private func handleMagnifyEvent(_ event: NSEvent) -> NSEvent? {
        guard onMagnifyChanged != nil || onMagnifyEnded != nil else { return event }
        guard let win = self.window, event.window === win, !self.isHiddenOrHasHiddenAncestor else {
            return event
        }

        if event.phase == .began || !isMagnifying {
            guard isPointerInsideView(event) else { return event }
        }

        switch event.phase {
        case .began:
            isMagnifying = true
            if event.magnification != 0 {
                onMagnifyChanged?(event.magnification)
            }
            return nil
        case .changed:
            isMagnifying = true
            onMagnifyChanged?(event.magnification)
            return nil
        case .ended, .cancelled:
            if isMagnifying {
                isMagnifying = false
                onMagnifyEnded?()
                return nil
            }
            return event
        default:
            if isPointerInsideView(event) {
                onMagnifyChanged?(event.magnification)
                return nil
            }
            return event
        }
    }

    private func handleScrollEvent(_ event: NSEvent) -> NSEvent? {
        guard let win = self.window,
              event.window === win,
              !self.isHiddenOrHasHiddenAncestor,
              event.hasPreciseScrollingDeltas,
              event.momentumPhase == [] else {
            return event
        }

        let isInside = isPointerInsideView(event)

        if event.phase == .began || axisLock == .none {
            guard isInside else { return event }
        }

        let dx = event.scrollingDeltaX
        // Normalize so physically moving fingers UP on the trackpad is always negative (matching DragGesture).
        let dy = event.isDirectionInvertedFromDevice ? event.scrollingDeltaY : -event.scrollingDeltaY

        switch event.phase {
        case .began:
            axisLock = .none
            accumulatedX = 0
            accumulatedY = 0
            lastDeltaX = 0
            lastDeltaY = 0
            return event

        case .changed:
            if axisLock == .none {
                let absX = abs(dx)
                let absY = abs(dy)
                guard absX > 1.0 || absY > 1.0 else { return event }
                if absX >= absY {
                    guard onHorizontalChanged != nil else { return event }
                    axisLock = .horizontal
                } else {
                    guard onVerticalChanged != nil else { return event }
                    axisLock = .vertical
                }
            }

            switch axisLock {
            case .horizontal:
                accumulatedX += dx * 1.15
                lastDeltaX = dx
                onHorizontalChanged?(accumulatedX)
                return nil
            case .vertical:
                accumulatedY += dy * 1.15
                lastDeltaY = dy
                onVerticalChanged?(accumulatedY)
                return nil
            case .none:
                return event
            }

        case .ended, .cancelled:
            let lock = axisLock
            let totalX = accumulatedX
            let totalY = accumulatedY
            let velX = lastDeltaX * 12.0
            let velY = lastDeltaY * 12.0

            axisLock = .none
            accumulatedX = 0
            accumulatedY = 0
            lastDeltaX = 0
            lastDeltaY = 0

            switch lock {
            case .horizontal:
                onHorizontalEnded?(totalX, velX)
                return nil
            case .vertical:
                onVerticalEnded?(totalY, velY)
                return nil
            case .none:
                return event
            }

        default:
            return event
        }
    }
}

/// Smooth two-finger horizontal swipe-to-go-back gesture container for library drill-down views.
struct SwipeBackGestureModifier: ViewModifier {
    let enabled: Bool
    let onBack: () -> Void

    @State private var swipeOffset: CGFloat = 0

    func body(content: Content) -> some View {
        let progress = min(1.0, abs(swipeOffset) / 140.0)
        content
            .offset(x: swipeOffset * 0.42)
            .opacity(Double(1.0 - 0.25 * progress))
            .overlay(alignment: swipeOffset >= 0 ? .leading : .trailing) {
                if enabled && abs(swipeOffset) > 10 {
                    Image(systemName: "chevron.backward.circle.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.35 + 0.65 * progress))
                        .padding(.horizontal, 14)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                if enabled {
                    TrackpadSwipeRepresentable(
                        onHorizontalChanged: { deltaX in
                            swipeOffset = max(-200, min(200, deltaX))
                        },
                        onHorizontalEnded: { totalX, velocity in
                            let projected = abs(totalX + velocity * 0.14)
                            if abs(totalX) > 65 || projected > 110 {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                    swipeOffset = totalX >= 0 ? 180 : -180
                                }
                                Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(75))
                                    swipeOffset = 0
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) {
                                        onBack()
                                    }
                                }
                            } else {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                    swipeOffset = 0
                                }
                            }
                        }
                    )
                }
            }
    }
}

extension View {
    func swipeBackGesture(enabled: Bool, onBack: @escaping () -> Void) -> some View {
        modifier(SwipeBackGestureModifier(enabled: enabled, onBack: onBack))
    }

    func onRightClick(_ action: @escaping () -> Void) -> some View {
        overlay {
            RightClickRepresentable(onRightClick: action)
        }
    }

    func onDoubleRightClick(_ action: @escaping () -> Void) -> some View {
        overlay {
            RightClickRepresentable(requiredClickCount: 2, onRightClick: action)
        }
    }
}

private struct RightClickRepresentable: NSViewRepresentable {
    var requiredClickCount: Int = 1
    let onRightClick: () -> Void

    func makeNSView(context: Context) -> RightClickNSView {
        let view = RightClickNSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.autoresizingMask = [.width, .height]
        view.requiredClickCount = requiredClickCount
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ nsView: RightClickNSView, context: Context) {
        nsView.requiredClickCount = requiredClickCount
        nsView.onRightClick = onRightClick
    }
}

private final class RightClickNSView: NSView {
    var requiredClickCount: Int = 1
    var onRightClick: (() -> Void)?
    private var monitor: Any?

    override var acceptsFirstResponder: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitor()
        } else {
            removeMonitor()
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self,
                  let win = self.window,
                  event.window === win,
                  !self.isHiddenOrHasHiddenAncestor else {
                return event
            }
            let local = self.convert(event.locationInWindow, from: nil)
            if self.bounds.contains(local) {
                if self.requiredClickCount <= 1 || event.clickCount >= self.requiredClickCount {
                    self.onRightClick?()
                    return nil
                }
            }
            return event
        }
    }

    private func removeMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
