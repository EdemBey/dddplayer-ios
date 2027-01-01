import SwiftUI

struct LampaView: View {
    @StateObject private var lampa: Lampa
    private let onExit: () -> Void

    init(address: URL, player: Player, onExit: @escaping () -> Void) {
        _lampa = StateObject(wrappedValue: Lampa(address: address, player: player, onExit: onExit))
        self.onExit = onExit
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let failure = lampa.failure {
                VStack(spacing: 20) {
                    Text(failure).multilineTextAlignment(.center)
                    HStack(spacing: 20) {
                        Button("Try again") { lampa.reload() }
                        Button("Close", action: onExit)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(40)
                #if os(tvOS)
                .onExitCommand(perform: onExit)
                #endif
            } else {
                #if os(tvOS)
                LampaScreen(lampa: lampa).ignoresSafeArea()
                #else
                LampaScreen(lampa: lampa).ignoresSafeArea(.keyboard)
                #endif
            }
        }
    }
}

private struct LampaScreen: UIViewRepresentable {
    let lampa: Lampa

    func makeUIView(context: Context) -> LampaContainer { LampaContainer(lampa) }
    func updateUIView(_ view: LampaContainer, context: Context) {}
}

private final class LampaContainer: UIView {
    private let lampa: Lampa

    init(_ lampa: Lampa) {
        self.lampa = lampa
        super.init(frame: .zero)
        lampa.web.frame = bounds
        lampa.web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(lampa.web)
        #if os(tvOS)
        // The keys go to the page as events, the page must not take the focus itself
        lampa.web.isUserInteractionEnabled = false
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.allowedTouchTypes = [UITouch.TouchType.indirect.rawValue as NSNumber]
        addGestureRecognizer(pan)
        #else
        // "Back", as on Android
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(swipedBack))
        edge.edges = .left
        addGestureRecognizer(edge)
        #endif
    }

    required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    #if os(iOS)
    @objc private func swipedBack(_ gesture: UIGestureRecognizer) {
        if gesture.state == .began { lampa.back() }
    }
    #else
    private var repeating: Task<Void, Never>?

    override var canBecomeFocused: Bool { true }

    /// Lampa's codes of the keys.
    private static let keys: [UIPress.PressType: Int] = [
        .leftArrow: 37, .upArrow: 38, .rightArrow: 39, .downArrow: 40, .select: 13, .menu: 27, .playPause: 179,
    ]

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            guard let key = Self.keys[press.type] else { super.pressesBegan([press], with: event); continue }
            lampa.key(key, down: true)
            repeating?.cancel()
            guard 37...40 ~= key else { continue }
            repeating = Task { [lampa] in
                try? await Task.sleep(for: .milliseconds(500))
                while !Task.isCancelled {
                    lampa.key(key, down: true)
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { released(presses) { super.pressesEnded($0, with: event) } }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { released(presses) { super.pressesCancelled($0, with: event) } }

    private func released(_ presses: Set<UIPress>, others: (Set<UIPress>) -> Void) {
        for press in presses {
            guard let key = Self.keys[press.type] else { others([press]); continue }
            repeating?.cancel()
            lampa.key(key, down: false)
        }
    }

    /// A finger on the remote's touch surface: a step for every part of the way.
    // shortcut: the length of a step is a guess, tune it on a real remote
    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let way = gesture.translation(in: self)
        guard gesture.state == .changed, max(abs(way.x), abs(way.y)) > 250 else { return }
        let key = abs(way.x) > abs(way.y) ? (way.x < 0 ? 37 : 39) : (way.y < 0 ? 38 : 40)
        lampa.key(key, down: true)
        lampa.key(key, down: false)
        gesture.setTranslation(.zero, in: self)
    }
    #endif
}
