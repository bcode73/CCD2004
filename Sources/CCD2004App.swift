import SwiftUI
import UIKit
import AudioToolbox

@main
@MainActor
struct CCD2004App: App {
    @StateObject private var store = StoreManager()

    var body: some Scene {
        WindowGroup {
            CameraStudioView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.lcdAmber)
        }
    }
}

// MARK: - Theme

enum Theme {
    static let body = Color(hex: 0x0D0D0D)
    static let panel = Color(hex: 0x17181A)
    static let panelHighlight = Color(hex: 0x232427)
    static let silver = Color(hex: 0xC8CCD0)
    static let silverLight = Color(hex: 0xF1F3F5)
    static let silverDark = Color(hex: 0x7D8186)
    static let lcdGreen = Color(hex: 0x9CFF57)
    static let lcdAmber = Color(hex: 0xFFB238)
    static let stampOrange = Color(hex: 0xFF6A1F)
    static let lcdBackground = Color(hex: 0x0A1207)

    static let silverGradient = LinearGradient(
        colors: [silverLight, silver, silverDark],
        startPoint: .top,
        endPoint: .bottom
    )

    static let brushedSilver = LinearGradient(
        colors: [Color(hex: 0xE6E9EC), Color(hex: 0xB9BDC2), Color(hex: 0xDADDE0), Color(hex: 0x9EA2A7)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let bezelGradient = LinearGradient(
        colors: [Color(hex: 0x2A2B2E), Color(hex: 0x121314), Color(hex: 0x1D1E20)],
        startPoint: .top,
        endPoint: .bottom
    )

    /// Classic 7-segment LCD face that ships with iOS. Falls back to the system font automatically.
    static func lcd(_ size: CGFloat) -> Font {
        .custom("DBLCDTempBlack", size: size)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

// MARK: - Haptics & Sounds

@MainActor
enum Haptics {
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private static let notification = UINotificationFeedbackGenerator()

    static func press() {
        mediumImpact.impactOccurred(intensity: 0.85)
    }

    static func light() {
        lightImpact.impactOccurred()
    }

    static func shutter() {
        heavyImpact.impactOccurred(intensity: 1.0)
    }

    static func success() {
        notification.notificationOccurred(.success)
    }

    static func error() {
        notification.notificationOccurred(.error)
    }
}

enum Sounds {
    /// iOS camera shutter sound.
    static func shutter() {
        AudioServicesPlaySystemSound(1108)
    }

    /// Short tactile "tock" used for hardware-style buttons.
    static func click() {
        AudioServicesPlaySystemSound(1104)
    }
}

// MARK: - Tactile button style

/// Every hardware button in the app uses this style: it squishes on press and fires a haptic tick.
struct TactileButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.93

    func makeBody(configuration: Configuration) -> some View {
        TactileButtonBody(configuration: configuration, pressedScale: pressedScale)
    }
}

private struct TactileButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let pressedScale: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(.spring(response: 0.18, dampingFraction: 0.6), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed {
                    Haptics.press()
                    Sounds.click()
                }
            }
    }
}

// MARK: - Concurrency helper

/// Wraps immutable CoreGraphics / UIKit values so they can cross into detached render tasks.
struct SendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
