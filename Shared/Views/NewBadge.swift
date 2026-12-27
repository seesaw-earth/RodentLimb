// NewBadge.swift — the "NEW" mark of a feature added in this version (shared by the Mac and the
// iPhone apps): white letters on a warm gradient capsule, a light that sweeps across it every few
// seconds and a soft glow. Still when Reduce Motion is on.

#if canImport(SwiftUI)
import SwiftUI

struct NewBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var glow = false

    private static let warm = Color(red: 1.0, green: 0.36, blue: 0.42)
    private static let gradient = LinearGradient(colors: [warm, Color(red: 1.0, green: 0.62, blue: 0.26)],
                                                 startPoint: .leading, endPoint: .trailing)

    var body: some View {
        Group {
            if reduceMotion {
                label
            } else {
                label
                    .keyframeAnimator(initialValue: 0.0, repeating: true) { content, phase in
                        content.overlay { Self.sweep(phase) }
                    } keyframes: { _ in
                        KeyframeTrack {
                            CubicKeyframe(1.0, duration: 0.9)
                            LinearKeyframe(1.0, duration: 2.4)
                        }
                    }
                    .shadow(color: Self.warm.opacity(glow ? 0.6 : 0.12), radius: glow ? 5 : 1.5)
                    .onAppear {
                        withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: true)) { glow = true }
                    }
            }
        }
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel(L("New", "新功能"))
    }

    private var label: some View {
        Text("NEW")
            .font(.system(size: 9.5, weight: .heavy, design: .rounded))
            .tracking(0.7)
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Self.gradient, in: Capsule())
    }

    /// A band of light crossing the capsule (`phase` 0 → 1, then a pause).
    nonisolated private static func sweep(_ phase: Double) -> some View {
        GeometryReader { g in
            LinearGradient(colors: [.clear, .white.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: g.size.width * 0.5)
                .offset(x: -g.size.width * 0.6 + CGFloat(phase) * g.size.width * 1.7)
        }
        .clipShape(Capsule())
        .allowsHitTesting(false)
    }
}
#endif
