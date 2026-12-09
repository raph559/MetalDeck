import SwiftUI

// A discreet mark on a cover: an update waits for the game. A dark tile like the Windows badge's, with the arrow in the
// glow colour. It comes in with a small scale and a fade, and with Reduce Motion with the fade alone.
struct UpdateBadge: View {
    // Its host's size for it, at its cover's scale.
    let side: CGFloat

    var body: some View {
        let side = CGFloat(updateBadgeSide(side))
        let shape = RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
        Image(systemName: "arrow.down")
            .font(.system(size: side * 0.5, weight: .bold))
            .foregroundStyle(Palette.glow)
            .frame(width: side, height: side)
            .background(Color(hex: 0x1c1b20, opacity: 0.86), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: max(side * 0.03, 1)))
            .accessibilityLabel("Update available")
    }
}

extension AnyTransition {
    static func updateBadge(calm: Bool, anchor: UnitPoint) -> AnyTransition {
        calm ? .opacity : .scale(scale: 0.5, anchor: anchor).combined(with: .opacity)
    }
}
