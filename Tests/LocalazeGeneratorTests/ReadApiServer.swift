/// A read API over the fixtures on 127.0.0.1, for running the generator
/// against a real socket. Plain BSD sockets, because Foundation has no HTTP
/// server and the package takes no dependency for one.

import Foundation

final class ReadApiServer: @unchecked Sendable {
    private let socket: Int32
    private let lock = NSLock()
    private var seen: [(path: String, key: String?)] = []
    let port: UInt16

    /// Every request, in order: its path and the key it carried.
    var requests: [(path: String, key: String?)] {
        lock.lock(); defer { lock.unlock() }
        return seen
    }

    /// Serves the fixture manifest and catalogs to `goodKey`, and 401 to
    /// anything else.
    init(goodKey: String = "good-key") throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0
                && listen(fd, 8) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        guard bound else {
            close(fd)
            throw CocoaError(.fileWriteUnknown)
        }
        socket = fd
        port = UInt16(bigEndian: address.sin_port)

        let thread = Thread { [self] in
            while true {
                let client = accept(socket, nil, nil)
                if client < 0 { return }
                handle(client, goodKey: goodKey)
            }
        }
        thread.start()
    }

    func stop() {
        shutdown(socket, SHUT_RDWR)
        close(socket)
    }

    private func handle(_ client: Int32, goodKey: String) {
        defer { close(client) }
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while !request.contains(Data("\r\n\r\n".utf8)) {
            let count = read(client, &buffer, buffer.count)
            if count <= 0 { return }
            request.append(buffer, count: count)
        }
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let target = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        let path = target.split(separator: "?").first.map(String.init) ?? target
        let key = lines.first { $0.lowercased().hasPrefix("x-localaze-key:") }
            .map { $0.dropFirst("x-localaze-key:".count).trimmingCharacters(in: .whitespaces) }
        lock.lock(); seen.append((target, key)); lock.unlock()

        let status: Int
        let body: String
        if key != goodKey {
            (status, body) = (401, #"{"detail":"A valid key is required."}"#)
        } else if path == "/api/v1/read/manifest" {
            (status, body) = (200, fixture("manifest.json"))
        } else {
            let language = path.split(separator: "/").last.map(String.init) ?? ""
            (status, body) = (200, fixture("catalogs/\(language).json"))
        }
        let bytes = Data(body.utf8)
        var response = Data(
            "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Unauthorized")\r\nContent-Type: application/json\r\nContent-Length: \(bytes.count)\r\nConnection: close\r\n\r\n".utf8)
        response.append(bytes)
        response.withUnsafeBytes { _ = write(client, $0.baseAddress, response.count) }
    }
}
