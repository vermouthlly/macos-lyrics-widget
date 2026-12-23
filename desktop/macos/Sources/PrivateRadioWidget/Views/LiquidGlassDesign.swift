import SwiftUI

enum LiquidGlassPalette {
    /// Apple Music signature vibrant rose/pink accent matching the macOS Liquid Glass player progress bar.
    static let appleMusicAccent = Color(red: 0.98, green: 0.19, blue: 0.45)
    static let appleMusicAccentSoft = Color(red: 1.0, green: 0.34, blue: 0.56)
}

/// Groups adjacent Liquid Glass elements inside a native `GlassEffectContainer` on macOS 26+.
struct AdaptiveGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Applies a subtle Liquid Glass surface for inner cards and sections so they layer harmoniously
/// inside a native `NSGlassEffectView` window without creating heavy opaque borders.
struct LiquidGlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let interactive: Bool
    let usesNativeGlass: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if usesNativeGlass, #available(macOS 26.0, *) {
            let glass: Glass = {
                var base: Glass = .regular
                if let tint {
                    base = base.tint(tint)
                }
                if interactive {
                    base = base.interactive()
                }
                return base
            }()
            content
                .glassEffect(glass, in: shape)
        } else {
            content
                .background(
                    shape
                        .fill(Color.primary.opacity(0.055))
                        .overlay(
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.28),
                                        Color.white.opacity(0.06),
                                        Color.black.opacity(0.08)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.75
                            )
                        )
                )
        }
    }
}

extension View {
    func liquidGlassCard(
        cornerRadius: CGFloat = 18,
        tint: Color? = nil,
        interactive: Bool = false,
        usesNativeGlass: Bool = false
    ) -> some View {
        modifier(LiquidGlassCardModifier(
            cornerRadius: cornerRadius,
            tint: tint,
            interactive: interactive,
            usesNativeGlass: usesNativeGlass
        ))
    }

    @ViewBuilder
    func adaptiveGlassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }
}

/// Interactive hover circle button style matching Apple Music's clean borderless transport controls.
struct GlassTransportButtonStyle: ButtonStyle {
    var hoverSize: CGFloat = 36

    func makeBody(configuration: Configuration) -> some View {
        GlassTransportButtonBody(configuration: configuration, hoverSize: hoverSize)
    }

    private struct GlassTransportButtonBody: View {
        let configuration: Configuration
        let hoverSize: CGFloat
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .frame(width: hoverSize, height: hoverSize)
                .background(
                    Circle()
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : (isHovering ? 0.09 : 0)))
                )
                .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
                .animation(.spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.15), value: isHovering)
                .contentShape(Circle())
                .onHover { hovering in
                    isHovering = hovering
                }
        }
    }
}

/// Compact circular icon button with soft Liquid Glass hover highlight for top utility bars.
struct GlassToolbarIconButtonStyle: ButtonStyle {
    var size: CGFloat = 26

    func makeBody(configuration: Configuration) -> some View {
        GlassToolbarIconBody(configuration: configuration, size: size)
    }

    private struct GlassToolbarIconBody: View {
        let configuration: Configuration
        let size: CGFloat
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isHovering ? Color.primary : Color.secondary)
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.18 : (isHovering ? 0.11 : 0.05)))
                        .overlay(
                            Circle().strokeBorder(Color.white.opacity(isHovering ? 0.28 : 0.14), lineWidth: 0.6)
                        )
                )
                .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
                .animation(.easeOut(duration: 0.14), value: isHovering)
                .animation(.spring(response: 0.2, dampingFraction: 0.75), value: configuration.isPressed)
                .contentShape(Circle())
                .onHover { hovering in
                    isHovering = hovering
                }
        }
    }
}
