import SwiftUI

/// Persisted visual skin. `navy` is the original look; `projection` is the cinema-room skin.
enum AppSkin: String, CaseIterable, Identifiable {
    case navy
    case projection
    var id: String { rawValue }
    var title: String {
        switch self {
        case .navy: return "深海蓝"
        case .projection: return "放映间"
        }
    }
    var subtitle: String {
        switch self {
        case .navy: return "原版深海军蓝"
        case .projection: return "中性炭黑 · 影视仪器感"
        }
    }
    static func named(_ raw: String) -> AppSkin { AppSkin(rawValue: raw) ?? .navy }
}

/// All colors and shape decisions used by the SwiftUI skin. Views read it through
/// `@Environment(\.appTheme)`, injected once at each window/sheet root.
struct AppTheme: Equatable {
    let skin: AppSkin
    let windowTop: Color
    let windowBottom: Color
    let sidebar: Color
    let toolbar: Color
    let actionBar: Color
    let canvas: Color
    let columnBackground: Color
    let panel: Color
    let card: Color
    let queueHeader: Color
    let queueBody: Color
    let border: Color
    let borderStrong: Color
    let accent: Color
    let success: Color
    let warning: Color
    let danger: Color
    let running: Color
    let primaryAction: Color
    let primaryActionText: Color
    let secondaryAction: Color
    let secondaryActionHover: Color
    let secondaryActionText: Color
    let secondaryActionBorder: Color
    let previewBackground: Color
    let noticeBackground: Color
    let errorBackground: Color
    let controlRadius: CGFloat
    let smallRadius: CGFloat
    let cardRadius: CGFloat
    let usesMonoDetails: Bool
    let transportLine: Color?
    let errorPanel: Color

    var rootGradient: LinearGradient {
        LinearGradient(colors: [windowTop, windowBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let navy = AppTheme(
        skin: .navy,
        windowTop: Color(red: 0.035, green: 0.09, blue: 0.18),
        windowBottom: Color(red: 0.025, green: 0.035, blue: 0.06),
        sidebar: Color(red: 0.055, green: 0.085, blue: 0.14),
        toolbar: Color(red: 0.055, green: 0.085, blue: 0.14),
        actionBar: Color(red: 0.045, green: 0.07, blue: 0.115),
        canvas: Color(red: 0.035, green: 0.055, blue: 0.09),
        columnBackground: Color(red: 0.045, green: 0.065, blue: 0.105),
        panel: Color(red: 0.055, green: 0.085, blue: 0.14),
        card: Color(red: 0.065, green: 0.10, blue: 0.16),
        queueHeader: Color(red: 0.055, green: 0.085, blue: 0.14),
        queueBody: Color(red: 0.045, green: 0.075, blue: 0.12),
        border: Color.white.opacity(0.10),
        borderStrong: Color.white.opacity(0.18),
        accent: Color.accentColor,
        success: Color(nsColor: .systemGreen),
        warning: Color(nsColor: .systemOrange),
        danger: Color(nsColor: .systemRed),
        running: Color(nsColor: .systemBlue),
        primaryAction: Color(red: 0.06, green: 0.42, blue: 0.82),
        primaryActionText: .white,
        secondaryAction: Color.white.opacity(0.09),
        secondaryActionHover: Color.white.opacity(0.14),
        secondaryActionText: Color.white.opacity(0.92),
        secondaryActionBorder: Color.white.opacity(0.10),
        previewBackground: Color.accentColor.opacity(0.055),
        noticeBackground: Color(red: 0.055, green: 0.085, blue: 0.14),
        errorBackground: Color(red: 0.16, green: 0.06, blue: 0.07),
        controlRadius: 7,
        smallRadius: 6,
        cardRadius: 12,
        usesMonoDetails: false,
        transportLine: nil,
        errorPanel: .black.opacity(0.55)
    )

    static let projection = AppTheme(
        skin: .projection,
        windowTop: Color(red: 0.047, green: 0.047, blue: 0.05),
        windowBottom: Color(red: 0.031, green: 0.031, blue: 0.035),
        sidebar: Color(red: 0.051, green: 0.051, blue: 0.056),
        toolbar: Color(red: 0.047, green: 0.047, blue: 0.05),
        actionBar: Color(red: 0.039, green: 0.039, blue: 0.043),
        canvas: Color(red: 0.039, green: 0.039, blue: 0.043),
        columnBackground: Color(red: 0.051, green: 0.051, blue: 0.056),
        panel: Color(red: 0.078, green: 0.078, blue: 0.086),
        card: Color(red: 0.090, green: 0.090, blue: 0.098),
        queueHeader: Color(red: 0.043, green: 0.043, blue: 0.047),
        queueBody: Color(red: 0.035, green: 0.035, blue: 0.039),
        border: Color(red: 0.161, green: 0.161, blue: 0.176),
        borderStrong: Color(red: 0.231, green: 0.231, blue: 0.259),
        accent: Color(red: 0.353, green: 0.784, blue: 0.98),
        success: Color(red: 0.188, green: 0.82, blue: 0.345),
        warning: Color(red: 0.961, green: 0.651, blue: 0.137),
        danger: Color(red: 1.0, green: 0.271, blue: 0.227),
        running: Color(red: 0.96, green: 0.96, blue: 0.97),
        primaryAction: Color(red: 0.96, green: 0.96, blue: 0.97),
        primaryActionText: Color(red: 0.039, green: 0.039, blue: 0.043),
        secondaryAction: Color.white.opacity(0.055),
        secondaryActionHover: Color.white.opacity(0.11),
        secondaryActionText: Color(red: 0.91, green: 0.91, blue: 0.925),
        secondaryActionBorder: Color.white.opacity(0.16),
        previewBackground: Color(red: 0.063, green: 0.063, blue: 0.07),
        noticeBackground: Color(red: 0.063, green: 0.063, blue: 0.07),
        errorBackground: Color(red: 0.102, green: 0.051, blue: 0.051),
        controlRadius: 4,
        smallRadius: 3,
        cardRadius: 5,
        usesMonoDetails: true,
        transportLine: Color(red: 0.96, green: 0.96, blue: 0.97),
        errorPanel: .black.opacity(0.72)
    )

    static func named(_ raw: String) -> AppTheme { named(AppSkin.named(raw)) }
    static func named(_ skin: AppSkin) -> AppTheme {
        switch skin { case .navy: return .navy; case .projection: return .projection }
    }
}

private struct AppThemeKey: EnvironmentKey {
    static let defaultValue: AppTheme = .navy
}

extension EnvironmentValues {
    var appTheme: AppTheme {
        get { self[AppThemeKey.self] }
        set { self[AppThemeKey.self] = newValue }
    }
}

extension View {
    /// Small helper for views presented in their own window/sheet: reads the persisted
    /// skin and injects the theme environment and tint in one step.
    func themedRoot() -> some View {
        modifier(ThemedRoot())
    }
}

private struct ThemedRoot: ViewModifier {
    @AppStorage("appSkin") private var skinRaw = AppSkin.navy.rawValue
    private var theme: AppTheme { .named(skinRaw) }
    func body(content: Content) -> some View {
        content
            .environment(\.appTheme, theme)
            .tint(theme.accent)
            .preferredColorScheme(.dark)
    }
}
