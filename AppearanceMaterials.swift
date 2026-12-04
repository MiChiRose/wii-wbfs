import AppKit
import SwiftUI

struct ThemeBackdrop: View {
    let palette: Palette
    var sidebar = false

    var body: some View {
        let field = sidebar ? palette.side : palette.canvas
        ZStack(alignment: .topLeading) {
            field
            if !palette.highContrast {
                LinearGradient(colors: [palette.panel.opacity(sidebar ? 0.52 : 0.8), .clear, palette.ink.opacity(0.055)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if palette.theme != .green {
                    ThemeGrain(theme: palette.theme, lightInk: palette.dark)
                        .blendMode(palette.dark ? .screen : .multiply)
                }
                if !sidebar && palette.theme == .wii {
                    RadialGradient(colors: [palette.accent.opacity(palette.dark ? 0.15 : 0.075), .clear],
                                   center: .topTrailing, startRadius: 24, endRadius: 400)
                }
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

private struct ThemeGrain: View {
    let theme: AppTheme
    let lightInk: Bool

    var body: some View {
        Canvas { context, size in
            let ink = lightInk ? Color.white : Color.black
            var marks = Path()
            switch theme {
            case .gameCube:
                for row in 0..<Int(size.height / 5) {
                    for column in 0..<Int(size.width / 5) {
                        let x = Double(column * 5) + Double(row % 2) * 2
                        marks.addEllipse(in: CGRect(x: x, y: Double(row * 5), width: 0.9, height: 0.9))
                    }
                }
                context.fill(marks, with: .color(ink.opacity(0.15)))
            case .wiiU:
                for row in stride(from: 0, to: Int(size.height), by: 3) {
                    marks.move(to: CGPoint(x: 0, y: row))
                    marks.addLine(to: CGPoint(x: size.width, y: CGFloat(row)))
                }
                context.stroke(marks, with: .color(ink.opacity(0.09)), lineWidth: 0.5)
            case .wii:
                for column in stride(from: -Int(size.height), to: Int(size.width), by: 16) {
                    marks.move(to: CGPoint(x: CGFloat(column), y: size.height))
                    marks.addLine(to: CGPoint(x: CGFloat(column) + size.height, y: 0))
                }
                context.stroke(marks, with: .color(ink.opacity(0.025)), lineWidth: 1)
            case .green: break
            }
        }
    }
}

struct RaisedSurface: View {
    let palette: Palette
    let radius: CGFloat
    var prominent = false
    var recessed = false

    var body: some View {
        let base = prominent ? palette.action : recessed ? palette.side : palette.panel
        let shape = RoundedRectangle(cornerRadius: radius)
        let highlight: Double = prominent ? 0.22 : palette.dark ? 0.11 : 0.72
        let shade: Double = prominent ? 0.20 : palette.dark ? 0.23 : 0.065
        shape.fill(base)
            .overlay {
                if !palette.highContrast {
                    shape.fill(LinearGradient(stops: [
                        .init(color: .white.opacity(recessed ? 0 : highlight), location: 0),
                        .init(color: .clear, location: 0.48),
                        .init(color: .black.opacity(recessed ? 0 : shade), location: 1)
                    ], startPoint: .top, endPoint: .bottom))
                    if prominent {
                        GeometryReader { geometry in
                            shape.fill(.white.opacity(0.13))
                                .frame(height: geometry.size.height * 0.47)
                                .blur(radius: 0.7)
                        }
                        .clipShape(shape)
                    }
                }
            }
            .overlay {
                shape.strokeBorder(prominent ? .black.opacity(0.26) : palette.line, lineWidth: 1)
                if !palette.highContrast {
                    shape.inset(by: 1)
                        .stroke(LinearGradient(colors: [.white.opacity(prominent ? 0.54 : 0.54), .clear, .black.opacity(0.08)],
                                               startPoint: .top, endPoint: .bottom), lineWidth: 1)
                }
            }
            .shadow(color: palette.highContrast || recessed ? .clear : .black.opacity(palette.dark ? 0.37 : 0.14),
                    radius: prominent ? 4 : 3, x: 0, y: 2)
            .accessibilityHidden(true)
    }
}

struct GlassButtonStyle: ButtonStyle {
    let palette: Palette
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(enabled ? Color.white : palette.muted)
            .padding(.horizontal, 15)
            .frame(minHeight: 31)
            .background {
                RaisedSurface(palette: palette, radius: 10, prominent: enabled, recessed: !enabled)
            }
            .brightness(configuration.isPressed ? -0.08 : 0)
            .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

struct ConsoleArt: View {
    let theme: AppTheme

    @MainActor private static let illustrations: [AppTheme: NSImage] = Dictionary(uniqueKeysWithValues:
        AppTheme.allCases.compactMap { theme in
            guard let url = Bundle.main.url(forResource: theme.rawValue, withExtension: "png", subdirectory: "Console Art"),
                  let image = NSImage(contentsOf: url) else { return nil }
            return (theme, image)
        }
    )

    var body: some View {
        if let image = Self.illustrations[theme] {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .padding(.vertical, 4)
                .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 2)
        } else {
            Image(systemName: theme == .green ? "opticaldisc" : "gamecontroller")
                .font(.system(size: 17, weight: .semibold))
        }
    }
}
