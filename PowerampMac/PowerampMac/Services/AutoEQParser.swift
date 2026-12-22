//
//  AutoEQParser.swift
//  PowerampMac
//
//  Parses Equalizer APO / AutoEQ `.txt` parametric EQ profiles into `PEQBand` arrays.
//

import Foundation

nonisolated struct AutoEQParseResult: Equatable, Sendable {
    var preampDB: Double?
    var bands: [PEQBand]
    var warnings: [String]
}

nonisolated enum AutoEQParser {
    /// Parses AutoEQ / Equalizer APO `.txt` text lines:
    /// - `Preamp: -4.2 dB`
    /// - `Filter N: ON|OFF PK|LS|LSC|HS|HSC|LP|LPQ|HP|HPQ Fc 1000 Hz Gain -2.5 dB Q 1.41`
    /// Respects `OFF`, ignores blanks and comments (`#`, `;`, `//`), and reports malformed lines cleanly.
    static func parse(_ text: String) -> AutoEQParseResult {
        var preampDB: Double?
        var bands: [PEQBand] = []
        var warnings: [String] = []

        let lines = text.components(separatedBy: .newlines)
        for (idx, rawLine) in lines.enumerated() {
            let lineNumber = idx + 1
            let trimmed = rawLine
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\u{2212}", with: "-")

            guard !trimmed.isEmpty else { continue }
            if trimmed.hasPrefix("#") || trimmed.hasPrefix(";") || trimmed.hasPrefix("//") {
                continue
            }

            // Strip inline comments starting with `#` or `;`
            let cleaned: String = {
                if let hashIdx = trimmed.firstIndex(of: "#") {
                    return trimmed[..<hashIdx].trimmingCharacters(in: .whitespaces)
                }
                if let semiIdx = trimmed.firstIndex(of: ";") {
                    return trimmed[..<semiIdx].trimmingCharacters(in: .whitespaces)
                }
                return trimmed
            }()
            guard !cleaned.isEmpty else { continue }

            let lower = cleaned.lowercased()

            if lower.hasPrefix("preamp:") {
                if let parsedPreamp = parsePreamp(cleaned) {
                    preampDB = PEQConstants.clampedPreampDB(parsedPreamp)
                } else {
                    warnings.append("Line \(lineNumber): Could not parse Preamp value (\(cleaned)).")
                }
                continue
            }

            if lower.hasPrefix("filter") {
                guard let parsedBand = parseFilterLine(cleaned, bandIndex: bands.count) else {
                    warnings.append("Line \(lineNumber): Could not parse filter (\(cleaned)).")
                    continue
                }
                if bands.count >= PEQConstants.maxBands {
                    warnings.append("Line \(lineNumber): Exceeded \(PEQConstants.maxBands)-band limit; remaining filters ignored.")
                    continue
                }
                bands.append(parsedBand)
                continue
            }

            // Ignore benign Equalizer APO header directives cleanly, warn on unknown content.
            if lower.hasPrefix("graphic") || lower.hasPrefix("device:") || lower.hasPrefix("channel:") || lower.hasPrefix("include:") {
                warnings.append("Line \(lineNumber): Unsupported directive ignored (\(cleaned)).")
            } else {
                warnings.append("Line \(lineNumber): Unrecognized line ignored (\(cleaned)).")
            }
        }

        return AutoEQParseResult(preampDB: preampDB, bands: bands, warnings: warnings)
    }

    private static func parsePreamp(_ line: String) -> Double? {
        guard let colonIdx = line.firstIndex(of: ":") else { return nil }
        let rhs = line[line.index(after: colonIdx)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = rhs.split(whereSeparator: { $0.isWhitespace })
        guard let first = tokens.first else { return nil }
        let numText = String(first)
            .replacingOccurrences(of: "dB", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)
        guard let value = Double(numText), value.isFinite else { return nil }
        return value
    }

    private static func parseFilterLine(_ line: String, bandIndex: Int) -> PEQBand? {
        guard let colonIdx = line.firstIndex(of: ":") else { return nil }
        let prefix = line[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
        guard prefix.hasPrefix("filter") else { return nil }

        let tokens = line[line.index(after: colonIdx)...]
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard tokens.count >= 4 else { return nil }

        let stateToken = tokens[0].uppercased()
        let enabled: Bool
        switch stateToken {
        case "ON": enabled = true
        case "OFF": enabled = false
        default: return nil
        }

        let typeToken = tokens[1].uppercased()
        guard let filterType = mapFilterType(typeToken) else { return nil }

        var freqHz: Double?
        var gainDB: Double?
        var qFactor: Double?

        var i = 2
        while i < tokens.count {
            let key = tokens[i].uppercased()
            if key == "FC" {
                guard i + 1 < tokens.count, let val = parseNumericToken(tokens[i + 1], stripping: "HZ") else {
                    return nil
                }
                freqHz = val
                i += 2
                if i < tokens.count && tokens[i].uppercased() == "HZ" {
                    i += 1
                }
            } else if key == "GAIN" {
                guard i + 1 < tokens.count, let val = parseNumericToken(tokens[i + 1], stripping: "DB") else {
                    return nil
                }
                gainDB = val
                i += 2
                if i < tokens.count && tokens[i].uppercased() == "DB" {
                    i += 1
                }
            } else if key == "Q" {
                guard i + 1 < tokens.count, let val = parseNumericToken(tokens[i + 1], stripping: "") else {
                    return nil
                }
                qFactor = val
                i += 2
            } else if key == "BW" || key == "OCT" {
                // Skip optional unrecognized trailing modifiers only if not corrupting required fields
                i += 1
            } else {
                i += 1
            }
        }

        guard let resolvedFreq = freqHz, resolvedFreq > 0.0 else { return nil }

        // Peaking and shelf filters require Gain; pass/notch filters default Gain to 0.0.
        let resolvedGain: Double
        if let g = gainDB {
            resolvedGain = g
        } else if filterType.supportsGain {
            return nil
        } else {
            resolvedGain = 0.0
        }

        let resolvedQ = qFactor ?? PEQConstants.toneShelfQ
        guard resolvedQ > 0.0 else { return nil }

        return PEQBand(
            enabled: enabled,
            type: filterType,
            freqHz: resolvedFreq,
            gainDB: resolvedGain,
            q: resolvedQ,
            routing: .stereo,
            colorHex: PEQConstants.defaultColor(forIndex: bandIndex),
            isLocked: false
        )
    }

    private static func mapFilterType(_ token: String) -> PEQFilterType? {
        switch token {
        case "PK", "PEQ": .peaking
        case "LS", "LSC": .lowShelf
        case "HS", "HSC": .highShelf
        case "LP", "LPQ": .lowPass
        case "HP", "HPQ": .highPass
        case "NO": .notch
        case "BP": .bandPass
        default: nil
        }
    }

    private static func parseNumericToken(_ raw: String, stripping unit: String) -> Double? {
        var cleaned = raw.replacingOccurrences(of: "\u{2212}", with: "-")
        if !unit.isEmpty {
            cleaned = cleaned.replacingOccurrences(of: unit, with: "", options: .caseInsensitive)
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let val = Double(cleaned), val.isFinite else { return nil }
        return val
    }
}
