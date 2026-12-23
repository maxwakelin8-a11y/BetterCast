import Foundation
import ProcessIO

/// The Unix socket between the command-line tool and the running app, open to this user only.
enum DictationCommandSocket {
    static var path: String { AppPaths.applicationSupport().appending(path: "command.sock").path }

    /// Nil when nobody is listening.
    static func send(
        _ request: DictationCommandRequest, path: String = path
    ) throws -> DictationCommandReply? {
        guard let socket = open() else { throw POSIXError(.EMFILE) }
        guard try withAddress(path, { connect(socket.fileDescriptor, $0, $1) }) == 0 else { return nil }
        guard isOurs(socket.fileDescriptor) else { return nil }
        try PipeFraming.write(request, to: socket, maximum: DictationCommandRequest.maximumBytes)
        return try PipeFraming.read(
            DictationCommandReply.self, from: socket, maximum: DictationCommandReply.maximumBytes)
    }

    fileprivate static func open() -> FileHandle? {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        prepare(descriptor)
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    fileprivate static func prepare(_ descriptor: Int32) {
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        // A client that has gone is an error to handle, not a signal that ends the app.
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    fileprivate static func isOurs(_ descriptor: Int32) -> Bool {
        var user = uid_t()
        var group = gid_t()
        return getpeereid(descriptor, &user, &group) == 0 && user == getuid()
    }

    fileprivate static func withAddress(
        _ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw POSIXError(.ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}

@MainActor
final class DictationCommandServer {
    typealias Handler = @MainActor (DictationCommandRequest) async -> DictationCommandReply

    private let path: String
    private let handler: Handler
    private var source: (any DispatchSourceRead)?

    var isListening: Bool { source != nil }

    init(path: String = DictationCommandSocket.path, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    func setListening(_ listens: Bool) throws {
        guard listens != isListening else { return }
        if listens { try start() } else { stop() }
    }

    private func start() throws {
        guard let socket = DictationCommandSocket.open() else { throw POSIXError(.EMFILE) }
        let descriptor = socket.fileDescriptor
        // One left by a crash would refuse every new bind.
        unlink(path)
        guard try DictationCommandSocket.withAddress(path, { bind(descriptor, $0, $1) }) == 0,
            chmod(path, 0o600) == 0, listen(descriptor, 16) == 0,
            fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0
        else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak self] in self?.accept(from: descriptor) }
        source.setCancelHandler { try? socket.close() }
        source.resume()
        self.source = source
    }

    private func stop() {
        source?.cancel()
        source = nil
        unlink(path)
    }

    private func accept(from listener: Int32) {
        let descriptor = Darwin.accept(listener, nil, nil)
        guard descriptor >= 0 else { return }
        let socket = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard DictationCommandSocket.isOurs(descriptor) else { return }
        DictationCommandSocket.prepare(descriptor)
        _ = fcntl(descriptor, F_SETFL, 0)
        // A client that stalls gives its thread back.
        var limit = timeval(tv_sec: 10, tv_usec: 0)
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(descriptor, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size))
        }
        Task { [handler] in await Self.serve(socket, handler) }
    }

    private static func serve(_ socket: FileHandle, _ handler: @escaping Handler) async {
        guard let request = await read(from: socket) else { return }
        let work = Task { await handler(request) }
        let hangUp = watchForHangUp(socket) { work.cancel() }
        let reply = await work.value
        hangUp?.cancel()
        await write(reply, to: socket)
    }

    /// Nothing more is ever sent, so the socket turns readable only once the client is gone.
    private static func watchForHangUp(
        _ socket: FileHandle, _ onHangUp: @escaping () -> Void
    ) -> (any DispatchSourceRead)? {
        let descriptor = fcntl(socket.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak source] in
            source?.cancel()
            onHangUp()
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    @concurrent
    private static func read(from socket: FileHandle) async -> DictationCommandRequest? {
        try? PipeFraming.read(
            DictationCommandRequest.self, from: socket, maximum: DictationCommandRequest.maximumBytes)
    }

    @concurrent
    private static func write(_ reply: DictationCommandReply, to socket: FileHandle) async {
        try? PipeFraming.write(reply, to: socket, maximum: DictationCommandReply.maximumBytes)
    }
}
