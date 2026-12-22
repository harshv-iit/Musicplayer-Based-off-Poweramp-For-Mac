//
//  FormatBadgeView.swift
//  PowerampMac
//

import SwiftUI

struct FormatBadgeView: View {
    let text: String
    let isHiRes: Bool
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if isHiRes && !compact {
                Circle()
                    .fill(Color(hex: "#FFB347"))
                    .frame(width: 5, height: 5)
            }
            Text(text)
                .font(.system(size: compact ? 10 : 11, weight: .semibold, design: .monospaced))
                .tracking(0.2)
                .lineLimit(1)
        }
        .padding(.horizontal, compact ? 6 : 9)
        .padding(.vertical, compact ? 2.5 : 4)
        .foregroundStyle(isHiRes ? Color(hex: "#FFD080") : Color.white.opacity(0.78))
        .background(
            Capsule(style: .continuous)
                .fill(isHiRes ? Color(hex: "#FFB347").opacity(0.16) : Color.white.opacity(0.09))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    isHiRes ? Color(hex: "#FFB347").opacity(0.35) : Color.white.opacity(0.14),
                    lineWidth: 0.75
                )
        )
    }
}
