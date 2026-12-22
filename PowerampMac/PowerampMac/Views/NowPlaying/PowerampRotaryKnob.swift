//
//  PowerampRotaryKnob.swift
//  PowerampMac
//
//  Tactile Poweramp-matched rotary knob with colored value arc, inner notch,
//  subtle scale ticks, vertical drag, double-click reset, and scroll-wheel fine adjustment.
//

import AppKit
import SwiftUI

enum PowerampConsolePalette {
    static let consoleBackground = Color(hex: "#050608")
    static let surfaceElevated = Color(hex: "#141518")
    static let surfaceCard = Color(hex: "#1B1C20")
    static let knobTop = Color(hex: "#323438")
    static let knobBottom = Color(hex: "#232528")
    static let knobRim = Color.white.opacity(0.22)

    static let arcGreen = Color(hex: "#1FE338")
    static let arcTeal = Color(hex: "#15E09B")
    static let arcOrange = Color(hex: "#FF9F10")
    static let arcCyan = Color(hex: "#12DCFF")
}

struct PowerampRotaryKnob: View {
    let title: String
    @Binding var value: Double
    var range: ClosedRange<Double> = 0.0...1.0
    var defaultValue: Double = 0.5
    var knobSize: CGFloat = 88
    var arcColor: Color = PowerampConsolePalette.arcGreen
    var isActive: Bool = true
    var isDisabled: Bool = false
    var isBipolar: Bool = false
    var stepPrecision: Double = 0.01
    var valueFormatter: (Double) -> String = { String(format: "%.2f", $0) }
    var dialHelp: String? = nil
    var numericInput: PowerampNumericInputConfig? = nil

    @Environment(\.numericInputCoordinator) private var numericInputCoordinator
    @State private var dragStartNormalized: Double?
    @State private var isHovering = false
    @State private var isHoveringReadout = false

    private var span: Double {
        max(1e-9, range.upperBound - range.lowerBound)
    }

    private var clampedValue: Double {
        let safe = value.isFinite ? value : defaultValue
        return min(range.upperBound, max(range.lowerBound, safe))
    }

    private var normalized: Double {
        min(1.0, max(0.0, (clampedValue - range.lowerBound) / span))
    }

    private var trackLineWidth: CGFloat {
        max(2.6, min(4.2, knobSize * 0.044))
    }

    private var capDiameter: CGFloat {
        max(24, knobSize - trackLineWidth * 4.0)
    }

    private var titleFontSize: CGFloat {
        knobSize < 68 ? 11 : 12.5
    }

    private var valueFontSize: CGFloat {
        knobSize < 68 ? 10.5 : 11.5
    }

    var body: some View {
        VStack(spacing: knobSize < 68 ? 4 : 6) {
            ZStack {
                // Subtle outer scale tick dots along the 270-degree sweep
                ForEach(0..<11, id: \.self) { index in
                    let frac = Double(index) / 10.0
                    let angleDeg = -135.0 + frac * 270.0
                    Circle()
                        .fill(Color.white.opacity(index == 5 && isBipolar ? 0.34 : 0.14))
                        .frame(width: 2, height: 2)
                        .offset(y: -(knobSize * 0.5 + 3.5))
                        .rotationEffect(.degrees(angleDeg))
                }

                // Background 270-degree track (7 o'clock to 5 o'clock)
                Circle()
                    .trim(from: 0.0, to: 0.75)
                    .stroke(
                        Color.white.opacity(isDisabled ? 0.06 : 0.10),
                        style: StrokeStyle(lineWidth: trackLineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(135))
                    .frame(width: knobSize, height: knobSize)

                // Colored active value arc
                valueArcView

                // Tactile matte knob cap
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                isDisabled ? Color.white.opacity(0.06) : PowerampConsolePalette.knobTop,
                                isDisabled ? Color.white.opacity(0.03) : PowerampConsolePalette.knobBottom
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: capDiameter, height: capDiameter)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isHovering && !isDisabled
                                    ? Color.white.opacity(0.36)
                                    : (isDisabled ? Color.white.opacity(0.08) : PowerampConsolePalette.knobRim),
                                lineWidth: 1.0
                            )
                    )
                    .shadow(color: .black.opacity(0.55), radius: 6, y: 3)

                // Poweramp-style pill notch indicator inside knob rim
                Capsule()
                    .fill(
                        isDisabled
                            ? Color.white.opacity(0.22)
                            : (isActive ? Color.white.opacity(0.92) : Color.white.opacity(0.52))
                    )
                    .frame(
                        width: max(3.0, capDiameter * 0.072),
                        height: max(6.5, capDiameter * 0.145)
                    )
                    .offset(y: -(capDiameter * 0.34))
                    .rotationEffect(.degrees(-135.0 + normalized * 270.0))
            }
            .frame(width: knobSize + 10, height: knobSize + 10)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovering = hovering
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { gesture in
                        guard !isDisabled else { return }
                        if dragStartNormalized == nil {
                            dragStartNormalized = normalized
                        }
                        let base = dragStartNormalized ?? normalized
                        let fineScale: Double = NSEvent.modifierFlags.contains(.shift) ? 420.0 : 145.0
                        let delta = -Double(gesture.translation.height) / fineScale
                        applyNormalized(base + delta)
                    }
                    .onEnded { _ in
                        dragStartNormalized = nil
                    }
            )
            .onTapGesture(count: 2) {
                guard !isDisabled else { return }
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                    value = defaultValue
                }
            }
            .overlay {
                if !isDisabled {
                    KnobScrollWheelRepresentable { deltaY in
                        // Fine step per scroll delta; Shift gives extra-fine control
                        let sensitivity: Double = NSEvent.modifierFlags.contains(.shift) ? 0.0015 : 0.0045
                        applyNormalized(normalized + deltaY * sensitivity)
                    }
                }
            }
            .help(dialHelp ?? "")

            Text(title)
                .font(.system(size: titleFontSize, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(isDisabled ? 0.32 : 0.92))
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            numericReadoutView
        }
    }

    private var canOpenNumericInput: Bool {
        !isDisabled && numericInput != nil && numericInputCoordinator != nil
    }

    @ViewBuilder
    private var numericReadoutView: some View {
        Text(valueFormatter(clampedValue))
            .font(.system(size: valueFontSize, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(
                .white.opacity(
                    isDisabled ? 0.22 : (isHoveringReadout && canOpenNumericInput ? 0.96 : (isActive ? 0.72 : 0.48))
                )
            )
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(isHoveringReadout && canOpenNumericInput ? Color.white.opacity(0.10) : Color.clear)
            )
            .contentShape(Rectangle())
            .onHover { hovering in
                isHoveringReadout = hovering
            }
            .onDirectRightClick(enabled: canOpenNumericInput) {
                guard let config = numericInput, let coordinator = numericInputCoordinator else { return }
                coordinator.present(
                    config.makeSpec(
                        fallbackTitle: title,
                        currentInternalValue: clampedValue,
                        internalRange: range,
                        onCommitInternal: { nextValue in
                            value = nextValue
                        }
                    )
                )
            }
            .help(canOpenNumericInput ? "Right-click to type value" : "")
    }

    @ViewBuilder
    private var valueArcView: some View {
        let resolvedColor: Color = {
            if isDisabled { return Color.white.opacity(0.12) }
            return isActive ? arcColor : arcColor.opacity(0.30)
        }()

        if isBipolar {
            let centerTrim = 0.375
            let currentTrim = normalized * 0.75
            let hasDeviation = abs(normalized - 0.5) >= 0.005

            if hasDeviation {
                let startTrim = min(centerTrim, currentTrim)
                let endTrim = max(centerTrim, currentTrim)
                Circle()
                    .trim(from: startTrim, to: endTrim)
                    .stroke(
                        resolvedColor,
                        style: StrokeStyle(lineWidth: trackLineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(135))
                    .frame(width: knobSize, height: knobSize)
            }
        } else {
            let endTrim = normalized * 0.75
            if endTrim > 0.003 {
                Circle()
                    .trim(from: 0.0, to: endTrim)
                    .stroke(
                        resolvedColor,
                        style: StrokeStyle(lineWidth: trackLineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(135))
                    .frame(width: knobSize, height: knobSize)
            }
        }
    }

    private func applyNormalized(_ nextNormalized: Double) {
        let clampedNorm = min(1.0, max(0.0, nextNormalized))
        let raw = range.lowerBound + clampedNorm * span
        let stepped: Double
        if stepPrecision > 0 {
            stepped = (raw / stepPrecision).rounded() * stepPrecision
        } else {
            stepped = raw
        }
        value = min(range.upperBound, max(range.lowerBound, stepped))
    }
}

/// Shared Poweramp-matched dark raised capsule pill button style.
struct PowerampPillButton: View {
    let title: String
    var isActive: Bool = false
    var isDisabled: Bool = false
    var activeColor: Color = PowerampConsolePalette.arcGreen
    var horizontalPadding: CGFloat = 16
    var height: CGFloat = 34
    let action: () -> Void

    private var labelColor: Color {
        if isDisabled { return Color.white.opacity(0.28) }
        return isActive ? Color.white : Color.white.opacity(0.88)
    }

    private var fillColor: Color {
        if isDisabled { return Color.white.opacity(0.03) }
        return isActive ? Color.white.opacity(0.18) : PowerampConsolePalette.surfaceElevated
    }

    private var strokeColor: Color {
        if isDisabled { return Color.white.opacity(0.10) }
        return isActive ? activeColor.opacity(0.65) : Color.white.opacity(0.24)
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isActive {
                    Circle()
                        .fill(activeColor)
                        .frame(width: 6, height: 6)
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundStyle(labelColor)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(Capsule().fill(fillColor))
            .overlay(Capsule().strokeBorder(strokeColor, lineWidth: 1.0))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}

private struct KnobScrollWheelRepresentable: NSViewRepresentable {
    let onScrollDelta: (Double) -> Void

    func makeNSView(context: Context) -> KnobScrollWheelNSView {
        let view = KnobScrollWheelNSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.autoresizingMask = [.width, .height]
        view.onScrollDelta = onScrollDelta
        return view
    }

    func updateNSView(_ nsView: KnobScrollWheelNSView, context: Context) {
        nsView.onScrollDelta = onScrollDelta
    }
}

private final class KnobScrollWheelNSView: NSView {
    var onScrollDelta: ((Double) -> Void)?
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
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  let win = self.window,
                  event.window === win,
                  !self.isHiddenOrHasHiddenAncestor else {
                return event
            }
            let local = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(local) else {
                return event
            }

            let rawDelta: Double
            if event.hasPreciseScrollingDeltas {
                // Upward scroll (positive delta in natural/non-natural normalized) increases knob value
                rawDelta = Double(event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY)
            } else {
                rawDelta = Double(event.scrollingDeltaY) * 6.0
            }

            if abs(rawDelta) > 0.01 {
                self.onScrollDelta?(rawDelta)
                return nil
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
