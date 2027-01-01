import AVFoundation
import SwiftUI
import UIKit
import VideoToolbox

/// Device diagnostics: device, screen, audio output and decoders, as text for a bug report.
enum DeviceInfoCollector {
    struct Section {
        let title: String
        let lines: [String]
    }

    static func collect() -> [Section] {
        [
            section("Device", device),
            section("Display", display),
            section("Audio output", audioOutput),
            section("Video decoders", videoDecoders),
        ]
    }

    static func text(_ sections: [Section]) -> String {
        sections.map { "== \($0.title) ==\n" + $0.lines.joined(separator: "\n") }.joined(separator: "\n\n")
    }

    private static func section(_ title: String, _ lines: () -> [String]) -> Section {
        Section(title: title, lines: (try? lines()) ?? ["Unavailable"])
    }

    private static func device() -> [String] {
        let info = ProcessInfo.processInfo
        let version = "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"))"
        var lines = [
            "Model: \(UIDevice.current.model)",
            "System: \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            "Player version: \(version)",
            "CPU cores: \(info.processorCount)",
            "Memory: \(info.physicalMemory / (1024 * 1024)) MB",
        ]
        var sysinfo = utsname()
        uname(&sysinfo)
        let machine = withUnsafeBytes(of: &sysinfo.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        lines.append("Machine: \(machine)")
        return lines
    }

    private static func display() -> [String] {
        let screen = UIScreen.main
        let size = screen.nativeBounds.size
        return [
            "Current mode: \(Int(size.width))×\(Int(size.height)) @ \(screen.scale)x",
            "Refresh rate: \(screen.maximumFramesPerSecond) Hz",
            "HDR: \(screen.traitCollection.displayGamut == .P3 ? "Wide color (P3)" : "sRGB")",
        ]
    }

    private static func audioOutput() -> [String] {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map { "\($0.portType.rawValue) (\($0.portName))" }
        return [
            "Outputs: \(outputs.isEmpty ? "none" : outputs.joined(separator: ", "))",
            "Sample rate: \(Int(session.sampleRate)) Hz",
            "Output channels: \(session.outputNumberOfChannels)",
        ]
        #else
        return ["Audio route is managed by the system on tvOS"]
        #endif
    }

    private static func videoDecoders() -> [String] {
        let codecs: [(String, CMVideoCodecType)] = [
            ("H.264", kCMVideoCodecType_H264),
            ("HEVC", kCMVideoCodecType_HEVC),
            ("ProRes", kCMVideoCodecType_AppleProRes422),
        ]
        var lines = codecs.map { name, type in
            "\(name): \(VTIsHardwareDecodeSupported(type) ? "hardware" : "software")"
        }
        lines.append("Built-in FFmpeg decoders: audio and video formats not supported by the system")
        return lines
    }
}

struct DeviceInfoView: View {
    private let report = DeviceInfoCollector.text(DeviceInfoCollector.collect())

    var body: some View {
        #if os(tvOS)
        // The remote scrolls only from row to row
        List(Array(report.split(separator: "\n").enumerated()), id: \.offset) { _, line in
            Group {
                if line.hasPrefix("== ") { SectionTitle(title: Text(line.trimmingCharacters(in: CharacterSet(charactersIn: "= ")))) } else { Text(line).font(.system(size: 27)) }
            }
            .focusable()
        }
        .page(Text("Device diagnostics"), icon: "appletv.fill")
        #else
        ScrollView {
            Text(report)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("Device diagnostics")
        #endif
    }
}
