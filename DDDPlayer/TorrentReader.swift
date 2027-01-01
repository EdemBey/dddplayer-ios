import AetherEngine
import Foundation
import Torrent

/// A file of a torrent as a byte source of the engine.
/// shortcut: the engine does not interrupt a read of a custom source on a seek (its CustomIOReaderBridge has no
/// interruptActiveRead), so with no peers a seek waits for the old block; patch the engine if it shows up
final class TorrentReader: IOReader, @unchecked Sendable {
    // Used by one demux thread at a time; only `cancel` comes from another one
    private let stream: TorrentStream
    private var position: Int64 = 0

    init(stream: TorrentStream) { self.stream = stream }

    let discImageProbeEnabled = false

    func read(_ buffer: UnsafeMutablePointer<UInt8>?, size: Int32) -> Int32 {
        guard let buffer else { return -1 }
        let count = stream.read(at: position, into: buffer, size: Int(size))
        if count > 0 { position += Int64(count) }
        return Int32(count)
    }

    func seek(offset: Int64, whence: Int32) -> Int64 {
        // The engine cancels a reader once and then may open it again, which begins with a seek
        stream.resume()
        let target: Int64
        switch whence {
        case SEEK_SET: target = offset
        case SEEK_CUR: target = position + offset
        case SEEK_END: target = stream.file.size + offset
        case 65536: return stream.file.size // AVSEEK_SIZE
        default: return -1
        }
        guard target >= 0 else { return -1 }
        position = target
        return target
    }

    func cancel() { stream.cancel() }

    // The stream closes when the engine releases the reader
    func close() { stream.cancel() }

    func makeIndependentReader() -> IOReader? {
        (try? stream.torrent.stream(stream.file)).map(TorrentReader.init)
    }
}
