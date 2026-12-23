@preconcurrency import AVFoundation
import DictationCore

/// Reads any audio or video file as the speech model wants it, a stretch at a time.
nonisolated final class DictationAudioFile {
    enum Failure: LocalizedError {
        case noAudio, unreadable

        var errorDescription: String? {
            switch self {
            case .noAudio: String(localized: "This file has no audio to transcribe.")
            case .unreadable: String(localized: "This file couldn't be read.")
            }
        }
    }

    let duration: Double
    private let reader: AVAssetReader
    private let output: AVAssetReaderAudioMixOutput

    @concurrent
    static func open(_ url: URL) async throws -> sending DictationAudioFile {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else {
            throw Failure.unreadable
        }
        guard !tracks.isEmpty else { throw Failure.noAudio }
        let duration = try await asset.load(.duration).seconds
        return try DictationAudioFile(asset: asset, tracks: tracks, duration: duration)
    }

    private init(asset: AVURLAsset, tracks: [AVAssetTrack], duration: Double) throws {
        self.duration = duration.isFinite ? duration : 0
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderAudioMixOutput(
            audioTracks: tracks,
            audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: DictationWire.sampleRate,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
        guard reader.canAdd(output) else { throw Failure.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw Failure.unreadable }
    }

    /// At least `count` samples unless the file ends first; empty once it has.
    func read(_ count: Int) throws -> [Float] {
        var samples: [Float] = []
        samples.reserveCapacity(count)
        while samples.count < count, let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let start = samples.count
            samples.append(contentsOf: repeatElement(0, count: length / MemoryLayout<Float>.size))
            let status = samples.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(
                    block, atOffset: 0, dataLength: length / MemoryLayout<Float>.size * 4,
                    destination: bytes.baseAddress! + start * MemoryLayout<Float>.size)
            }
            guard status == noErr else { throw Failure.unreadable }
        }
        if reader.status == .failed { throw reader.error ?? Failure.unreadable }
        return samples
    }

    /// Speech at a third of a megabyte a minute, which any player opens.
    static func write(_ samples: [Float], to url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: DictationWire.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 40_000
        ]
        let file = try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        var start = 0
        while start < samples.count {
            let count = min(DictationWire.sampleRate * 10, samples.count - start)
            guard
                let buffer = AVAudioPCMBuffer(
                    pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count))
            else { throw Failure.unreadable }
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer {
                buffer.floatChannelData![0].update(from: $0.baseAddress! + start, count: count)
            }
            try file.write(from: buffer)
            start += count
        }
    }
}
