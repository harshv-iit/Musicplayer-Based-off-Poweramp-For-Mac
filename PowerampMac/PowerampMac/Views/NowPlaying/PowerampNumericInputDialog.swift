//
//  PowerampNumericInputDialog.swift
//  PowerampMac
//
//  Poweramp-style dark matte numeric entry modal + direct AppKit right-click hit area.
//

import AppKit
import Foundation
import Observation
import SwiftUI

// MARK: - Numeric Parsing & Formatting

nonisolated enum PowerampNumericInputParser {
    static let defaultUnitSuffixes: [String] = ["%", "dB", "ms", "Hz"]

    /// Formats a parameter value for pre-selection in the numeric modal, up to `maxDecimals` places (default 3).
    /// Uses POSIX decimal separator and trims redundant trailing fractional zeros (e.g. `49.162` -> `"49.162"`, `30.0` -> `"30"`).
    static func formatEditable(_ value: Double, maxDecimals: Int = 3) -> String {
        guard value.isFinite else { return "0" }
        let decimals = max(0, min(6, maxDecimals))
        let scale = pow(10.0, Double(decimals))
        let rounded = (value * scale).rounded() / scale
        let normalized = abs(rounded) < (0.5 / scale) ? 0.0 : rounded

        let raw = String(format: "%.*f", decimals, normalized)
        guard raw.contains(".") else { return raw == "-0" ? "0" : raw }

        var trimmed = raw
        while trimmed.hasSuffix("0") {
            trimmed.removeLast()
        }
        if trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        if trimmed == "-0" || trimmed.isEmpty {
            return "0"
        }
        return trimmed
    }

    /// Parses user-entered numeric text, stripping optional unit suffixes (`%`, `dB`, `ms`, `Hz`),
    /// clamping valid finite values to `range`, and returning `nil` for invalid/garbage input.
    static func parse(
        _ rawInput: String,
        clampingTo range: ClosedRange<Double>,
        unitSuffixes: [String] = defaultUnitSuffixes
    ) -> Double? {
        var text = rawInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{2212}", with: "-") // Unicode minus

        guard !text.isEmpty else { return nil }

        // Strip a single trailing unit suffix (case-insensitive), allowing optional whitespace before it.
        let sortedSuffixes = unitSuffixes.sorted { $0.count > $1.count }
        for suffix in sortedSuffixes {
            guard !suffix.isEmpty else { continue }
            if text.count >= suffix.count {
                let start = text.index(text.endIndex, offsetBy: -suffix.count)
                if text[start...].caseInsensitiveCompare(suffix) == .orderedSame {
                    text = text[..<start].trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
        }

        guard !text.isEmpty else { return nil }

        // Reject hex literals (`0x...`), non-finite tokens (`nan`, `inf`), and underscores (`1_000`)
        let lower = text.lowercased()
        if lower.contains("x") || lower.contains("inf") || lower.contains("nan") || lower.contains("_") {
            return nil
        }

        // Strict decimal number check (optional leading +/-, digits with optional decimal point, optional exponent).
        guard isStrictDecimalNumber(text) else { return nil }

        guard let parsed = Double(text), parsed.isFinite else {
            return nil
        }

        return min(range.upperBound, max(range.lowerBound, parsed))
    }

    private static func isStrictDecimalNumber(_ s: String) -> Bool {
        var index = s.startIndex
        if index < s.endIndex && (s[index] == "+" || s[index] == "-") {
            index = s.index(after: index)
        }
        guard index < s.endIndex else { return false }

        var hasDigits = false
        var hasDecimalPoint = false

        while index < s.endIndex {
            let ch = s[index]
            if ch.isASCII && ch.isNumber {
                hasDigits = true
                index = s.index(after: index)
            } else if ch == "." && !hasDecimalPoint {
                hasDecimalPoint = true
                index = s.index(after: index)
            } else {
                return false
            }
        }

        return hasDigits
    }
}

// MARK: - Modal Spec, Knob Config & Coordinator

struct PowerampNumericInputSpec: Identifiable {
    static let volumeJumpWarning = "The value change may result in a volume jump. Take off headphones before changing!"

    let id = UUID()
    let title: String
    let currentValue: Double
    let displayRange: ClosedRange<Double>
    let unitSuffix: String
    let rangeCaption: String
    let showsVolumeJumpWarning: Bool
    let maxDecimals: Int
    let onCommit: (Double) -> Void

    init(
        title: String,
        currentValue: Double,
        displayRange: ClosedRange<Double>,
        unitSuffix: String = "",
        rangeCaption: String? = nil,
        showsVolumeJumpWarning: Bool = false,
        maxDecimals: Int = 3,
        onCommit: @escaping (Double) -> Void
    ) {
        self.title = title
        self.currentValue = currentValue
        self.displayRange = displayRange
        self.unitSuffix = unitSuffix
        self.rangeCaption = rangeCaption ?? Self.defaultRangeCaption(displayRange, unitSuffix: unitSuffix, maxDecimals: maxDecimals)
        self.showsVolumeJumpWarning = showsVolumeJumpWarning
        self.maxDecimals = maxDecimals
        self.onCommit = onCommit
    }

    var initialText: String {
        PowerampNumericInputParser.formatEditable(currentValue, maxDecimals: maxDecimals)
    }

    private static func defaultRangeCaption(
        _ range: ClosedRange<Double>,
        unitSuffix: String,
        maxDecimals: Int
    ) -> String {
        let minText = PowerampNumericInputParser.formatEditable(range.lowerBound, maxDecimals: maxDecimals)
        let maxText = PowerampNumericInputParser.formatEditable(range.upperBound, maxDecimals: maxDecimals)
        let suffix = unitSuffix.isEmpty ? "" : unitSuffix
        return "Valid range: \(minText) – \(maxText)\(suffix)"
    }
}

/// Optional numeric-dialog configuration baked into `PowerampRotaryKnob` (and reusable in Session 3).
struct PowerampNumericInputConfig {
    var title: String?
    var displayScale: Double = 1.0
    var unitSuffix: String = ""
    var rangeCaption: String?
    var showsVolumeJumpWarning: Bool = false
    var maxDecimals: Int = 3

    static func percent(
        title: String? = nil,
        showsVolumeJumpWarning: Bool = true,
        maxDecimals: Int = 3
    ) -> PowerampNumericInputConfig {
        PowerampNumericInputConfig(
            title: title,
            displayScale: 100.0,
            unitSuffix: "%",
            rangeCaption: "Valid range: 0 – 100%",
            showsVolumeJumpWarning: showsVolumeJumpWarning,
            maxDecimals: maxDecimals
        )
    }

    static func balance(title: String? = nil) -> PowerampNumericInputConfig {
        PowerampNumericInputConfig(
            title: title,
            displayScale: 1.0,
            unitSuffix: "",
            rangeCaption: "Valid range: -1.00 – +1.00",
            showsVolumeJumpWarning: false,
            maxDecimals: 3
        )
    }

    static func unitNormalized(
        title: String? = nil,
        showsVolumeJumpWarning: Bool = false
    ) -> PowerampNumericInputConfig {
        PowerampNumericInputConfig(
            title: title,
            displayScale: 1.0,
            unitSuffix: "",
            rangeCaption: "Valid range: 0.000 – 1.000",
            showsVolumeJumpWarning: showsVolumeJumpWarning,
            maxDecimals: 3
        )
    }

    static func decibels(
        title: String? = nil,
        minDB: Double,
        maxDB: Double,
        showsVolumeJumpWarning: Bool = true
    ) -> PowerampNumericInputConfig {
        PowerampNumericInputConfig(
            title: title,
            displayScale: 1.0,
            unitSuffix: "dB",
            rangeCaption: String(format: "Valid range: %.1f – %+.1f dB", minDB, maxDB),
            showsVolumeJumpWarning: showsVolumeJumpWarning,
            maxDecimals: 3
        )
    }

    static func frequencyHz(
        title: String? = nil,
        minHz: Double = 20,
        maxHz: Double = 20_000
    ) -> PowerampNumericInputConfig {
        PowerampNumericInputConfig(
            title: title,
            displayScale: 1.0,
            unitSuffix: "Hz",
            rangeCaption: "Valid range: \(Int(minHz)) – \(Int(maxHz)) Hz",
            showsVolumeJumpWarning: false,
            maxDecimals: 2
        )
    }

    static func qFactor(
        title: String? = nil,
        minQ: Double = 0.1,
        maxQ: Double = 10.0
    ) -> PowerampNumericInputConfig {
        PowerampNumericInputConfig(
            title: title,
            displayScale: 1.0,
            unitSuffix: "",
            rangeCaption: String(format: "Valid range: %.2f – %.2f", minQ, maxQ),
            showsVolumeJumpWarning: false,
            maxDecimals: 3
        )
    }

    func makeSpec(
        fallbackTitle: String,
        currentInternalValue: Double,
        internalRange: ClosedRange<Double>,
        onCommitInternal: @escaping (Double) -> Void
    ) -> PowerampNumericInputSpec {
        let scale = (displayScale.isFinite && displayScale > 0) ? displayScale : 1.0
        let displayRange = (internalRange.lowerBound * scale)...(internalRange.upperBound * scale)
        return PowerampNumericInputSpec(
            title: title ?? fallbackTitle,
            currentValue: currentInternalValue * scale,
            displayRange: displayRange,
            unitSuffix: unitSuffix,
            rangeCaption: rangeCaption,
            showsVolumeJumpWarning: showsVolumeJumpWarning,
            maxDecimals: maxDecimals,
            onCommit: { clampedDisplayValue in
                let internalVal = clampedDisplayValue / scale
                let clampedInternal = min(internalRange.upperBound, max(internalRange.lowerBound, internalVal))
                onCommitInternal(clampedInternal)
            }
        )
    }
}

@MainActor
@Observable
final class PowerampNumericInputCoordinator {
    var activeRequest: PowerampNumericInputSpec?

    var isPresented: Bool {
        activeRequest != nil
    }

    func present(_ request: PowerampNumericInputSpec) {
        withAnimation(.easeOut(duration: 0.14)) {
            activeRequest = request
        }
    }

    func dismiss() {
        withAnimation(.easeIn(duration: 0.12)) {
            activeRequest = nil
        }
    }
}

private struct PowerampNumericInputCoordinatorKey: EnvironmentKey {
    static let defaultValue: PowerampNumericInputCoordinator? = nil
}

extension EnvironmentValues {
    var numericInputCoordinator: PowerampNumericInputCoordinator? {
        get { self[PowerampNumericInputCoordinatorKey.self] }
        set { self[PowerampNumericInputCoordinatorKey.self] = newValue }
    }
}

// MARK: - Poweramp-Style Dark Matte Numeric Modal Dialog

struct PowerampNumericInputDialog: View {
    let spec: PowerampNumericInputSpec
    let onDismiss: () -> Void

    @State private var inputText: String
    @State private var showInvalidHint = false
    @State private var isHoveringOK = false
    @State private var isHoveringCancel = false

    init(spec: PowerampNumericInputSpec, onDismiss: @escaping () -> Void) {
        self.spec = spec
        self.onDismiss = onDismiss
        _inputText = State(initialValue: spec.initialText)
    }

    var body: some View {
        ZStack {
            // Subtly dimmed translucent backdrop
            Color.black.opacity(0.54)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    onDismiss()
                }

            // Elevated dark matte rounded dialog card (Poweramp-matched)
            VStack(alignment: .leading, spacing: 0) {
                Text(spec.title)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.bottom, 18)

                // Auto-focused underlined numeric field with pre-selected text
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    PowerampUnderlinedTextField(
                        text: $inputText,
                        onCommit: commitInput,
                        onCancel: onDismiss
                    )
                    .frame(height: 36)
                    .frame(maxWidth: .infinity)

                    if !spec.unitSuffix.isEmpty {
                        Text(spec.unitSuffix)
                            .font(.system(size: 16, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.42))
                    }
                }
                .padding(.bottom, 5)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(showInvalidHint ? PowerampConsolePalette.arcOrange : Color.white.opacity(0.92))
                        .frame(height: 2)
                }

                // Valid range caption + headphone safety warning
                VStack(alignment: .leading, spacing: 6) {
                    Text(spec.rangeCaption)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.56))

                    if spec.showsVolumeJumpWarning {
                        Text(PowerampNumericInputSpec.volumeJumpWarning)
                            .font(.system(size: 12.5, weight: .regular))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if showInvalidHint {
                        Text("Enter a valid number (value unchanged).")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .foregroundStyle(PowerampConsolePalette.arcOrange)
                    }
                }
                .padding(.top, 14)

                // Action Row: Cancel + Raised-Pill OK
                HStack(spacing: 14) {
                    Spacer(minLength: 0)

                    Button(action: onDismiss) {
                        Text("Cancel")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.white.opacity(isHoveringCancel ? 1.0 : 0.88))
                            .padding(.horizontal, 16)
                            .frame(height: 38)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .onHover { isHoveringCancel = $0 }

                    Button(action: commitInput) {
                        Text("OK")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(minWidth: 78)
                            .padding(.horizontal, 18)
                            .frame(height: 38)
                            .background(
                                Capsule().fill(
                                    Color(hex: isHoveringOK ? "#62656A" : "#525458")
                                )
                            )
                            .overlay(
                                Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                            )
                            .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                    }
                    .buttonStyle(.plain)
                    .onHover { isHoveringOK = $0 }
                }
                .padding(.top, 22)
            }
            .padding(.horizontal, 26)
            .padding(.top, 24)
            .padding(.bottom, 22)
            .frame(maxWidth: 388)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color(hex: "#212225"))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.9)
            )
            .shadow(color: .black.opacity(0.68), radius: 30, y: 12)
            .padding(.horizontal, 20)
            .onChange(of: inputText) { _, _ in
                if showInvalidHint {
                    showInvalidHint = false
                }
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .onKeyPress(.return) {
            commitInput()
            return .handled
        }
    }

    private func commitInput() {
        guard let parsed = PowerampNumericInputParser.parse(inputText, clampingTo: spec.displayRange) else {
            showInvalidHint = true
            return
        }
        spec.onCommit(parsed)
        onDismiss()
    }
}

// MARK: - AppKit Auto-Focused Underlined NSTextField

private struct PowerampUnderlinedTextField: NSViewRepresentable {
    @Binding var text: String
    let onCommit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> AutoSelectingTextField {
        let field = AutoSelectingTextField()
        field.delegate = context.coordinator
        field.stringValue = text
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.focusRingType = .none
        field.textColor = .white
        field.font = NSFont.monospacedDigitSystemFont(ofSize: 24, weight: .bold)
        field.alignment = .left
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.allowsEditingTextAttributes = false
        return field
    }

    func updateNSView(_ nsView: AutoSelectingTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PowerampUnderlinedTextField

        init(_ parent: PowerampUnderlinedTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.text = control.stringValue
                parent.onCommit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }
    }
}

private final class AutoSelectingTextField: NSTextField {
    private var didInitialFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !didInitialFocus else { return }
        didInitialFocus = true

        DispatchQueue.main.async { [weak self] in
            guard let self, let win = self.window else { return }
            win.makeFirstResponder(self)
            self.selectText(nil)
            if let editor = self.currentEditor() as? NSTextView {
                editor.insertionPointColor = .white
                editor.selectedTextAttributes = [
                    .backgroundColor: NSColor(white: 0.44, alpha: 0.90),
                    .foregroundColor: NSColor.white
                ]
                editor.setSelectedRange(NSRange(location: 0, length: (self.stringValue as NSString).length))
            }
        }
    }
}

// MARK: - Direct Right-Click AppKit Hit Area (No Context Menu)

extension View {
    /// Attaches a direct AppKit `rightMouseDown` handler onto the view's own bounds (no macOS context menu).
    /// Left-clicks, drags, double-clicks, hovers, and scroll events pass straight through untouched.
    func onDirectRightClick(enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        overlay {
            if enabled {
                DirectRightClickRepresentable(onRightClick: action)
            }
        }
    }

    /// Reusable helper allowing any parameter numeric readout (e.g., Session 3 Preamp, Gain, Freq, Q)
    /// to open the Poweramp-style numeric input modal on one direct right-click.
    func powerampNumericInput(
        coordinator: PowerampNumericInputCoordinator?,
        enabled: Bool = true,
        spec: @escaping () -> PowerampNumericInputSpec
    ) -> some View {
        onDirectRightClick(enabled: enabled && coordinator != nil) {
            coordinator?.present(spec())
        }
    }
}

private struct DirectRightClickRepresentable: NSViewRepresentable {
    let onRightClick: () -> Void

    func makeNSView(context: Context) -> DirectRightClickNSView {
        let view = DirectRightClickNSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.autoresizingMask = [.width, .height]
        view.onRightClick = onRightClick
        return view
    }

    func updateNSView(_ nsView: DirectRightClickNSView, context: Context) {
        nsView.onRightClick = onRightClick
    }
}

private final class DirectRightClickNSView: NSView {
    var onRightClick: (() -> Void)?

    override var acceptsFirstResponder: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHiddenOrHasHiddenAncestor, let event = NSApp.currentEvent else {
            return nil
        }
        let isRightClick = event.type == .rightMouseDown ||
            event.type == .rightMouseUp ||
            (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isRightClick else {
            return nil
        }
        let localPoint = superview.map { convert(point, from: $0) } ?? point
        return bounds.contains(localPoint) ? self : nil
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }

    override func rightMouseUp(with event: NSEvent) {
        // Consume right-mouse-up so no system context menu is displayed.
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            onRightClick?()
        } else {
            super.mouseDown(with: event)
        }
    }
}
