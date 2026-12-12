import SwiftUI

enum GlassSupport {
    /// Liquid Glass on macOS 26 and later, materials before that.
    static var usesLiquidGlass: Bool {
        #if DEBUG
        if DebugLaunch.forcesMaterials { return false }
        #endif
        if #available(macOS 26, *) { return true }
        return false
    }
}

/// A floating surface: Liquid Glass on macOS 26+, a material with the mockup's border before that.
///
/// Both sit on a dark scrim (`scrim`, 0 to 1) that is part of the content, so it covers the glass: the grey 11 pt
/// labels on the surface keep a 4.5:1 contrast even over a pure white picture (at 0.93 the worst case is 4.7:1
/// for #98989D and 5.3:1 for #A1A1A6). What shows through is a hint of the picture's colour, as in the mockup's
/// 86% tint over a blur.
private struct FloatingGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color
    let scrim: Double

    func body(content: Content) -> some View {
        if #available(macOS 26, *), GlassSupport.usesLiquidGlass {
            content
                .background(tint.opacity(scrim), in: shape)
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(tint.opacity(scrim), in: shape)
                .background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(Theme.glassBorder, lineWidth: 1) }
        }
    }
}

extension View {
    func floatingGlass<S: InsettableShape>(in shape: S, tint: Color, scrim: Double = 0.93) -> some View {
        modifier(FloatingGlass(shape: shape, tint: tint, scrim: scrim))
    }
}

/// Lets the glass shapes inside it sample the same backdrop (`GlassEffectContainer` on macOS 26+).
struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26, *), GlassSupport.usesLiquidGlass {
            GlassEffectContainer(spacing: 24) { content }
        } else {
            content
        }
    }
}

/// A faint highlight under the pointer, for the plain buttons and rows that float on the glass.
private struct HoverHighlight: ViewModifier {
    let cornerRadius: CGFloat
    var isActive = true
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(
                Color.white.opacity(isActive && isHovering ? 0.10 : 0),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { isHovering = $0 }
    }
}

extension View {
    func hoverHighlight(cornerRadius: CGFloat, isActive: Bool = true) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius, isActive: isActive))
    }
}
