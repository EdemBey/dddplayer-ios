import CoreImage.CIFilterBuiltins
import SwiftUI

/// The last events of the player for a bug report. Only the host of a link is written: the rest of it has tokens.
enum PlayLog {
    private static let key = "play_log"
    static let limit = 200
    private static let lock = NSLock()

    static var lines: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ event: String) {
        lock.withLock {
            let stamp = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            UserDefaults.standard.set(Array((lines + ["\(stamp) \(redact(event).prefix(300))"]).suffix(limit)), forKey: key)
        }
    }

    /// Where a link leads, without what follows the host: `https://host`, `magnet`, `file`.
    static func host(_ link: String) -> String {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased() else { return "?" }
        guard let host = url.host(percentEncoded: false) else { return scheme == "magnet" ? "magnet" : scheme }
        return "\(scheme)://\(host)"
    }

    private static let links = try! NSRegularExpression(pattern: #"(?i)\b([a-z][a-z0-9+.-]*)://(?:[^/\s"'?#]*@)?([^\s"'/?#:@]*)[^\s"']*"#)
    private static let magnets = try! NSRegularExpression(pattern: #"(?i)magnet:\?\S*"#)

    /// The text of an error may hold a link with a token in it.
    static func redact(_ text: String) -> String {
        var text = text
        for (expression, template) in [(links, "$1://$2"), (magnets, "magnet")] {
            text = expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
        }
        return text
    }
}

/// Apple TV cannot share a file: while its screen is open the log is a page at an address of the home network, with a random code in it.
/// Nothing leaves the device.
@MainActor
final class LogShare: ObservableObject {
    @Published private(set) var address: String?

    func open(_ report: String) {
        close()
        guard let host = DlnaClient.localAddresses().first(where: { !$0.hasPrefix("169.254.") }),
              let base = LocalServer.shared.openCheck(at: host) else { return }
        let code = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        LocalServer.shared.checkPage = { path in
            path == "/" + code
                ? HTTPReply(status: 200, headers: ["Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store"], body: Data(report.utf8))
                : nil
        }
        address = "\(base)/\(code)"
    }

    func close() {
        guard address != nil else { return }
        LocalServer.shared.checkPage = nil
        Task { await Turbo.shared.closeCheckWhenIdle() }
        address = nil
    }
}

enum QRCode {
    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}
