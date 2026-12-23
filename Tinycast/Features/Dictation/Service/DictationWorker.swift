import DictationCore
import Foundation
import ProcessIO

final class DictationWorker: Sendable {
    private let process: Process
    private let input: FileHandle
    private let output: FileHandle
    private let exit: ProcessExit
    private let queue = DispatchQueue(label: "com.tinycast.dictation-worker", qos: .userInitiated)

    init(executable: URL = HelperExecutable.dictation, arguments: [String] = []) throws {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw POSIXError(.EIO)
        }
        self.exit = try process.runObservingExit()
        self.process = process
        self.input = input.fileHandleForWriting
        self.output = output.fileHandleForReading
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
    }

    func transcribe(
        _ samples: [Float], request: DictationWire.Request,
        onReady: @escaping @MainActor @Sendable () -> Void
    ) async throws -> DictationTranscript {
        try Task.checkCancellation()
        guard samples.count == request.sampleCount, (0...DictationWire.maximumSamples).contains(samples.count)
        else {
            throw DictationWire.Failure.unavailable
        }
        let timeout = 60 + samples.count / DictationWire.sampleRate * 2
        let deadline = Task.detached(priority: .utility) {
            do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
            self.terminate()
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            let responses = AsyncThrowingStream<DictationWire.Response, Error>(
                bufferingPolicy: .bufferingOldest(2)
            ) { continuation in
                queue.async {
                    do {
                        try PipeFraming.write(
                            request, to: self.input, maximum: DictationWire.maximumMessageBytes)
                        guard
                            let ready = try PipeFraming.read(
                                DictationWire.Response.self, from: self.output,
                                maximum: DictationWire.maximumMessageBytes),
                            ready.id == request.id, ready.status == .ready
                        else {
                            throw DictationWire.Failure.unavailable
                        }
                        continuation.yield(ready)
                        guard !samples.isEmpty else { continuation.finish(); return }
                        try samples.withUnsafeBytes { try self.input.write(contentsOf: $0) }
                        guard
                            let result = try PipeFraming.read(
                                DictationWire.Response.self, from: self.output,
                                maximum: DictationWire.maximumMessageBytes),
                            result.id == request.id, result.status == .result
                        else {
                            throw DictationWire.Failure.unavailable
                        }
                        continuation.yield(result)
                        continuation.finish()
                    } catch {
                        self.terminate()
                        continuation.finish(throwing: error)
                    }
                }
            }
            var transcript = samples.isEmpty ? DictationTranscript("") : nil
            for try await response in responses {
                if response.status == .ready { await onReady() }
                if response.status == .result { transcript = response.transcript }
            }
            try Task.checkCancellation()
            guard let transcript else { throw DictationWire.Failure.unavailable }
            return transcript
        } onCancel: {
            self.terminate()
        }
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    func stop() async {
        terminate()
        await withCheckedContinuation { continuation in
            queue.async {
                self.exit.wait()
                try? self.input.close()
                try? self.output.close()
                continuation.resume()
            }
        }
    }
}
