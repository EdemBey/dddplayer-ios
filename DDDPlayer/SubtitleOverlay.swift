import AetherEngine
import AVFoundation
import SwiftUI

/// Draws the subtitles that are due: the engine only decodes them.
struct SubtitleOverlay: View {
    @ObservedObject var engine: AetherEngine
    @ObservedObject var clock: PlaybackClock
    /// Height taken by the controls at the bottom.
    let bottomInset: CGFloat

    var body: some View {
        let time = clock.sourceTime
        let cues = engine.isSubtitleActive ? engine.subtitleCues.filter { $0.startTime <= time && time < $0.endTime } : []
        GeometryReader { proxy in
            let size = proxy.size
            // shortcut: ASS anchors, fonts and effects are ignored, only top or bottom; use libass for full styling
            VStack(spacing: 4) {
                ForEach(cues.filter(isTop)) { text($0, height: size.height) }
                Spacer()
                ForEach(cues.filter { !isTop($0) }) { text($0, height: size.height) }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, size.height * 0.06)
            .padding(.bottom, max(size.height * 0.06, bottomInset))
            .padding(.horizontal, size.width * 0.08)
            ForEach(cues) { cue in
                if case .image(let image) = cue.body {
                    let rect = frame(of: image, in: size)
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
            Text(text)
                .font(.system(size: max(17, height * 0.05), weight: .medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .shadow(color: .black, radius: 1).shadow(color: .black, radius: 1).shadow(color: .black, radius: 3)
        }
    }

    private func attributed(_ cue: SubtitleCue) -> AttributedString? {
        switch cue.body {
        case .text(let text): return AttributedString(text)
        case .richText(let runs):
            return runs.reduce(into: AttributedString()) { result, run in
                var part = AttributedString(run.text)
                var style: InlinePresentationIntent = []
                if run.isBold { style.insert(.stronglyEmphasized) }
                if run.isItalic { style.insert(.emphasized) }
                part.inlinePresentationIntent = style
                if run.isUnderlined { part.underlineStyle = .single }
                if let c = run.color {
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
