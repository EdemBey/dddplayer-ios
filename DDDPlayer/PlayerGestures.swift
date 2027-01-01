#if os(iOS)
import AetherEngine
import Combine
import SwiftUI

/// What the finger does on the picture, ported from PlayerTouchHandler.kt: the side of a vertical swipe decides
/// between brightness (left) and volume (right), a horizontal one goes by `.swipeAction`.
@MainActor
final class PlayerGestures: ObservableObject {
    enum Mode { case volume, brightness, horizontal, ignored }

    var mode: Mode?
    var isPinching = false
    var pinchFrom = 100.0
    var seekFrom: Double?
    /// In the middle of the screen: the target of a swipe.
    @Published var hint: String?
    /// A bar at the side while brightness or volume changes.
    @Published private(set) var level: (icon: String, value: Double, onRight: Bool)?
    /// What the double taps in a row add up to: negative is back.
    @Published private(set) var tapSeconds = 0

    private var last = CGSize.zero
    private var originalBrightness: CGFloat?
    private var hiding: Task<Void, Never>?
    private var tapHiding: Task<Void, Never>?

    private var screen: UIScreen? { (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen }

    /// Handles a vertical swipe itself. For a horizontal one it returns the distance so far.
    func swipe(_ value: DragGesture.Value, in size: CGSize, volumeAndBrightness: Bool, engine: AetherEngine) -> CGFloat? {
        if mode == nil {
            let t = value.translation
            if abs(t.width) > abs(t.height) {
                // A swipe from the edge is the system's Back gesture
                mode = value.startLocation.x < 24 || value.startLocation.x > size.width - 24 ? .ignored : .horizontal
            } else {
                mode = !volumeAndBrightness ? .ignored : value.startLocation.x > size.width / 2 ? .volume : .brightness
            }
            last = t
        }
        // Up is plus
        let delta = -(value.translation.height - last.height) / size.height * 1.5
        last = value.translation
        switch mode {
        case .volume:
            engine.volume = min(max(engine.volume + Float(delta * 1.2), 0), 1)
            show("speaker.wave.2.fill", Double(engine.volume), onRight: true)
        case .brightness:
            guard let screen else { break }
            originalBrightness = originalBrightness ?? screen.brightness
            screen.brightness = min(max(screen.brightness + delta, 0.01), 1)
            show("sun.max.fill", Double(screen.brightness), onRight: false)
        case .horizontal: return value.translation.width
        default: break
        }
        return nil
    }

    func endSwipe() {
        mode = nil
        seekFrom = nil
        hint = nil
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { level = nil }
        }
    }

    func tapped(forward: Bool) {
        if forward != (tapSeconds > 0) { tapSeconds = 0 }
        tapSeconds += forward ? 15 : -15
        tapHiding?.cancel()
        tapHiding = Task {
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { tapSeconds = 0 }
        }
    }

    /// The brightness is the screen's, not the window's: it is given back on leaving.
    func restoreBrightness() {
        if let originalBrightness { screen?.brightness = originalBrightness }
        originalBrightness = nil
    }

    private func show(_ icon: String, _ value: Double, onRight: Bool) {
        level = (icon, value, onRight)
    }
}

/// The marks of the gestures above the picture.
struct PlayerGestureHints: View {
    @ObservedObject var gestures: PlayerGestures

    var body: some View {
        ZStack {
            if let level = gestures.level {
                HStack {
                    if level.onRight { Spacer() }
                    VStack(spacing: 8) {
                        Image(systemName: level.icon)
                        ZStack(alignment: .bottom) {
                            Capsule().fill(.white.opacity(0.3))
                            Capsule().fill(.white).frame(height: 120 * level.value)
                        }
                        .frame(width: 6, height: 120)
                    }
                    .padding(14)
                    .playerGlass(cornerRadius: 20)
                    .padding(.horizontal, 24)
                    if !level.onRight { Spacer() }
                }
            }
            if gestures.tapSeconds != 0 {
                HStack {
                    if gestures.tapSeconds > 0 { Spacer() }
                    Label("\(abs(gestures.tapSeconds).formatted()) s", systemImage: gestures.tapSeconds > 0 ? "forward.fill" : "backward.fill")
                        .font(.title3.bold().monospacedDigit())
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .playerGlass(cornerRadius: 24)
                        .padding(.horizontal, 48)
                    if gestures.tapSeconds < 0 { Spacer() }
                }
            }
            if let hint = gestures.hint {
                Text(verbatim: hint).font(.title3.bold().monospacedDigit()).lineLimit(1)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .playerGlass(cornerRadius: 24)
            }
        }
        .foregroundStyle(.white)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.15), value: gestures.tapSeconds)
        .animation(.easeOut(duration: 0.15), value: gestures.level?.onRight)
    }
}

/// The Picture in Picture window of the engine. `canStartAutomaticallyFromInline` is `.autoPip`: the window opens when the app is left.
@MainActor
final class PlayerPiP: ObservableObject {
    @Published private(set) var isPossible = false
    private var session: PictureInPictureSession?
    private var subscription: AnyCancellable?

    func attach(_ engine: AetherEngine) {
        guard session == nil, PictureInPictureSession.isSupported else { return }
        let session = PictureInPictureSession(engine: engine)
        session.canStartAutomaticallyFromInline = Settings.bool(.autoPip)
        subscription = session.$isPossible.sink { [weak self] in self?.isPossible = $0 }
        self.session = session
    }

    func start() { session?.start() }

    func release() {
        subscription = nil
        session = nil
        isPossible = false
    }
}
#endif
