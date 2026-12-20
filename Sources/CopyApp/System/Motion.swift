import SwiftUI

/// One motion language for the whole app. Mechanical, interruptible, no decorative bounce.
/// Every call site resolves through `reduceMotion` so Reduce Motion never gets movement or scale.
enum Motion {
    /// Hover, tiny state swaps, drag highlight, browser mode cross-fade.
    static let micro = Animation.easeOut(duration: 0.12)
    /// Button release (the only place with a very small bounce).
    static let press = Animation.spring(duration: 0.14, bounce: 0.12)
    /// Selection, banner background, empty state swaps.
    static let selection = Animation.easeOut(duration: 0.16)
    /// Banners, disclosures, inline list insertions/removals.
    static let standard = Animation.spring(duration: 0.24, bounce: 0)
    /// Copy preview and task queue drawer.
    static let panel = Animation.spring(duration: 0.28, bounce: 0)
    /// Exits are always faster and never overshoot.
    static let panelExit = Animation.easeIn(duration: 0.18)
    /// Task card insertion / reorder (only enabled for a small visible set).
    static let cardReorder = Animation.spring(duration: 0.26, bounce: 0)
    /// Completion seal.
    static let statusStamp = Animation.spring(duration: 0.30, bounce: 0.18)
    /// Progress bar interpolation; the data source updates at most ~6 Hz.
    static let progress = Animation.linear(duration: 0.18)
    /// Reduce Motion fallback: opacity only.
    static let reduceFade = Animation.easeInOut(duration: 0.14)

    static func resolve(_ normal: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduceFade : normal
    }
    /// `nil` animation for changes that should be instantaneous under Reduce Motion (progress, chevrons).
    static func optional(_ normal: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : normal
    }
    /// Panel-style entrance explains where something came from; Reduce Motion degrades to opacity only.
    static func slideIn(_ edge: Edge = .bottom, reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: edge).combined(with: .opacity), removal: .opacity)
    }
}

extension View {
    /// Runs an explicit, user-triggered animation while honoring Reduce Motion.
    func motion<T: Equatable>(_ animation: Animation, value: T, reduceMotion: Bool) -> some View {
        self.animation(Motion.resolve(animation, reduceMotion: reduceMotion), value: value)
    }
}
