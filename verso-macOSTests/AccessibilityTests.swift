import AppKit
import Testing
@testable import Verso

struct EditorThemeContrastTests {
    private func luminance(_ color: NSColor) -> Double {
        let srgb = color.usingColorSpace(.sRGB)!
        func linear(_ value: CGFloat) -> Double {
            let c = Double(value)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(srgb.redComponent)
            + 0.7152 * linear(srgb.greenComponent)
            + 0.0722 * linear(srgb.blueComponent)
    }

    private func contrast(_ a: NSColor, _ b: NSColor) -> Double {
        let first = luminance(a), second = luminance(b)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    @Test func syntaxColorsMeetWCAGAAOnTheirBackground() {
        var colors: [(String, NSColor)] = []
        var background = NSColor.white
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            background = EditorTheme.background.usingColorSpace(.sRGB)!
            colors = [
                ("comment", EditorTheme.comment), ("command", EditorTheme.command),
                ("keyword", EditorTheme.keyword), ("argument", EditorTheme.argument),
                ("math", EditorTheme.math), ("heading", EditorTheme.heading),
                ("error", EditorTheme.error), ("warning", EditorTheme.warning),
            ].map { ($0.0, $0.1.usingColorSpace(.sRGB)!) }
        }
        for (name, color) in colors {
            #expect(contrast(color, background) >= 4.5, "\(name) has insufficient contrast")
        }

        NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
            background = EditorTheme.background.usingColorSpace(.sRGB)!
            colors = [
                ("comment", EditorTheme.comment), ("command", EditorTheme.command),
                ("keyword", EditorTheme.keyword), ("argument", EditorTheme.argument),
                ("math", EditorTheme.math), ("heading", EditorTheme.heading),
                ("error", EditorTheme.error), ("warning", EditorTheme.warning),
            ].map { ($0.0, $0.1.usingColorSpace(.sRGB)!) }
        }
        for (name, color) in colors {
            #expect(contrast(color, background) >= 4.5, "dark \(name) has insufficient contrast")
        }
    }
}