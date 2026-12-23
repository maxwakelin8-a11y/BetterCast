import DictationCore
import Foundation
import ProcessIO

@main
enum DictationHelper {
    static func main() {
        let input = FileHandle.standardInput
        let output = FileHandle.standardOutput
        guard fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { exit(1) }
        var recognizer: CohereRecognizer?
        var loaded: DictationModel?
        func answer(_ response: DictationWire.Response) throws {
            try PipeFraming.write(response, to: output, maximum: DictationWire.maximumMessageBytes)
        }
        do {
            while let request = try PipeFraming.read(
                DictationWire.Request.self, from: input, maximum: DictationWire.maximumMessageBytes)
            {
                guard getppid() != 1 else { throw DictationInferenceError.parentExited }
                guard (0...DictationWire.maximumSamples).contains(request.sampleCount),
                    request.directory.isFileURL
                else {
                    throw DictationInferenceError.invalidAudio
                }
                if loaded != request.model {
                    recognizer = nil
                    loaded = nil
                    recognizer = try? CohereRecognizer(
                        weights: request.directory.appending(path: request.model.weights))
                    guard recognizer != nil else {
                        try answer(.init(id: request.id, status: .failed))
                        continue
                    }
                    loaded = request.model
                }
                guard let recognizer else { throw DictationInferenceError.incompatibleModel }
                try answer(.init(id: request.id, status: .ready))
                guard request.sampleCount > 0 else { continue }
                try autoreleasepool {
                    let samples = try readSamples(request.sampleCount, from: input)
                    let transcript = try? recognizer.transcribe(
                        samples, style: request.style, timed: request.timed)
                    try answer(
                        .init(
                            id: request.id, status: transcript == nil ? .failed : .result,
                            transcript: transcript))
                }
            }
        } catch {
            exit(1)
        }
    }

    private static func readSamples(_ count: Int, from input: FileHandle) throws -> [Float] {
        let data = try PipeFraming.readExactly(count * MemoryLayout<Float>.size, from: input)
        let samples = [Float](unsafeUninitializedCapacity: count) { buffer, initialized in
            data.withUnsafeBytes { UnsafeMutableRawBufferPointer(buffer).copyMemory(from: $0) }
            initialized = count
        }
        guard samples.allSatisfy({ $0.isFinite }) else { throw DictationInferenceError.invalidAudio }
        return samples
    }
}
