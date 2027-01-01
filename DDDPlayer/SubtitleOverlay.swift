import AetherEngine
import AVFoundation
import SwiftUI

/// Draws the subtitles that are due: the engine only decodes them.
struct SubtitleOverlay: View {
    @ObservedObject var engine: AetherEngine
    @ObservedObject var clock: PlaybackClock
    /// Positive shows them later than the file says, seconds.
    let delay: Double
    /// Height taken by the controls at the bottom.
    let bottomInset: CGFloat

    // The style of the Android player (`sub_*` settings); the overlay is redrawn when the settings screen closes
    private let size = Double(Settings.int(.subtitleSize)) / 100
    private let textColor = Color(argb: Settings.int(.subtitleColor))
    private let backgroundColor = Color(argb: Settings.int(.subtitleBackground))
    private let edgeColor = Color(argb: Settings.int(.subtitleEdgeColor))
    private let edge = Settings.int(.subtitleEdge)
    private let bottom = Double(Settings.int(.subtitleBottom)) / 100
    private let embedded = Settings.bool(.subtitleEmbedded)
    private let font = Settings.int(.subtitleFont)

    var body: some View {
        let time = clock.sourceTime - delay
        let cues = engine.isSubtitleActive ? engine.subtitleCues.filter { $0.startTime <= time && time < $0.endTime } : []
        // The second language is at the top, away from the first
        let second = engine.isSubtitleActive ? engine.secondarySubtitleCues.filter { $0.startTime <= time && time < $0.endTime } : []
        GeometryReader { proxy in
            let area = proxy.size
            // shortcut: ASS anchors, fonts and effects are ignored, only top or bottom; use libass for full styling
            VStack(spacing: 4) {
                ForEach(second) { text($0, height: area.height) }
                ForEach(cues.filter(isTop)) { text($0, height: area.height) }
                Spacer()
                ForEach(cues.filter { !isTop($0) }) { text($0, height: area.height) }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, area.height * 0.06)
            .padding(.bottom, max(area.height * bottom, bottomInset))
            .padding(.horizontal, area.width * 0.08)
            ForEach(cues) { cue in
                if case .image(let image) = cue.body {
                    let rect = frame(of: image, in: area)
                    Image(decorative: image.cgImage, scale: 1).resizable()
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func isTop(_ cue: SubtitleCue) -> Bool { (cue.placement?.alignment ?? 2) >= 7 }

    @ViewBuilder private func text(_ cue: SubtitleCue, height: CGFloat) -> some View {
        if let text = attributed(cue) {
            let shape = Text(text)
                .font(self.font(height: height))
                .foregroundStyle(textColor)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 6)
                .background(backgroundColor, in: RoundedRectangle(cornerRadius: 4))
            switch edge {
            case 1:
                // No stroke for text in SwiftUI: shadows without blur at every side draw the outline
                shape.shadow(color: edgeColor, radius: 0, x: 1.2, y: 0).shadow(color: edgeColor, radius: 0, x: -1.2, y: 0)
                    .shadow(color: edgeColor, radius: 0, x: 0, y: 1.2).shadow(color: edgeColor, radius: 0, x: 0, y: -1.2)
                    .shadow(color: edgeColor, radius: 1.5)
            case 2: shape.shadow(color: edgeColor, radius: 2, x: 2, y: 2)
            case 3: shape.shadow(color: edgeColor, radius: 0, x: 1, y: 1).shadow(color: edgeColor, radius: 0, x: -1, y: -1)
            case 4: shape.shadow(color: edgeColor, radius: 0, x: -1, y: 1).shadow(color: edgeColor, radius: 0, x: 1, y: -1)
            default: shape
            }
        }
    }

    /// 0 default, 1 sans, 2 bold sans, 3 condensed, 4 serif, 5 monospaced: the list of the Android settings.
    private func font(height: CGFloat) -> Font {
        let base = Font.system(size: max(12, height * 0.05 * size), weight: font == 2 ? .bold : .medium, design: font == 4 ? .serif : font == 5 ? .monospaced : .default)
        return font == 3 ? base.width(.condensed) : base
    }

    private func attributed(_ cue: SubtitleCue) -> AttributedString? {
        switch cue.body {
        case .text(let text): return AttributedString(text)
        case .richText(let runs):
            return runs.reduce(into: AttributedString()) { result, run in
                var part = AttributedString(run.text)
                var style: InlinePresentationIntent = []
                if embedded, run.isBold { style.insert(.stronglyEmphasized) }
                if embedded, run.isItalic { style.insert(.emphasized) }
                part.inlinePresentationIntent = style
                if run.isUnderlined { part.underlineStyle = .single }
                if embedded, let c = run.color {
                    part.foregroundColor = Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
                }
                result += part
            }
        case .image: return nil
        }
    }

    /// The subtitle canvas is as wide as the picture and has the same centre (a disc's canvas is taller than a cropped video).
    private func frame(of image: SubtitleImage, in size: CGSize) -> CGRect {
        let video = CGSize(width: max(1, Int(engine.sourceVideoWidth)), height: max(1, Int(engine.sourceVideoHeight)))
        let picture = AVMakeRect(aspectRatio: video, insideRect: CGRect(origin: .zero, size: size))
        let canvas = image.canvasSize == .zero ? video : image.canvasSize
        let height = picture.width * canvas.height / canvas.width
        let p = image.position
        return CGRect(x: picture.minX + p.minX * picture.width, y: picture.midY - height / 2 + p.minY * height,
                      width: p.width * picture.width, height: p.height * height)
    }
}

extension Color {
    /// From 0xAARRGGBB, the colours of the settings.
    init(argb: Int) {
        self.init(.sRGB, red: Double((argb >> 16) & 255) / 255, green: Double((argb >> 8) & 255) / 255, blue: Double(argb & 255) / 255,
                  opacity: Double((argb >> 24) & 255) / 255)
    }
}
