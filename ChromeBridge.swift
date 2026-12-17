import AppKit
import Foundation
import Network

enum PaperProvider: String, CaseIterable {
    case chatGPT = "ChatGPT"
    case gemini = "Gemini"

    var home: String {
        switch self {
        case .chatGPT: return "https://chatgpt.com/"
        case .gemini: return "https://gemini.google.com/app"
        }
    }
}

/// Serves one selected PDF to the extension. The listener is private to this Mac and this job.
final class ChromePaperBridge {
    let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let downloadName: String
    private let pdf: Data
    private let metadata: Data
    private let listener: NWListener
    private let queue = DispatchQueue(label: "local.paperdrop.chrome")
    private let chunkSize = 1024 * 1024

    init(paper: LibraryPaper, library: PaperLibrary, analysis: PaperPrompt? = nil) throws {
        let source = try library.uploadPDF(for: paper)
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...128 * 1024 * 1024).contains(size) else {
            throw PaperDropError("Chrome 自动交接支持 128 MB 以内的 PDF。")
        }
        pdf = try Data(contentsOf: source, options: .mappedIfSafe)
        guard pdf.count == size else { throw PaperDropError("原文 PDF 已变化，请重试。") }
        downloadName = "PaperDrop-\(token.prefix(20)).pdf"
        metadata = try JSONSerialization.data(withJSONObject: [
            "filename": paper.title + ".pdf",
            "prompt": try analysis?.body ?? library.translationPrompt(downloadName: downloadName),
            "chunks": (pdf.count + chunkSize - 1) / chunkSize
        ])
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start(provider: PaperProvider) async throws -> URL {
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listener.stateUpdateHandler = nil
                    guard let port = self.listener.port else {
                        continuation.resume(throwing: PaperDropError("无法启动 Chrome 交接。"))
                        return
                    }
                    continuation.resume(returning: port.rawValue)
                case .failed(let error):
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                case .cancelled:
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: CancellationError())
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                connection.start(queue: self.queue)
                self.receive(connection, request: Data())
            }
            listener.start(queue: queue)
        }
        return URL(string: "\(provider.home)#paperdrop=\(port).\(token)")!
    }

    func close() { listener.cancel() }

    private func receive(_ connection: NWConnection, request: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            guard let self, error == nil, let data else { connection.cancel(); return }
            let request = request + data
            guard request.count <= 8192 else { connection.cancel(); return }
            if let end = request.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(connection, request: String(decoding: request[..<end.lowerBound], as: UTF8.self))
            } else if !done {
                self.receive(connection, request: request)
            } else {
                connection.cancel()
            }
        }
    }

    private func respond(_ connection: NWConnection, request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines.first?.split(separator: " ") ?? []
        let authorized = lines.dropFirst().contains { $0.lowercased() == "x-paperdrop: " + token }
        let parts = first.count == 3 ? first[1].split(separator: "/") : []
        guard authorized, first.first == "GET", parts.count == 2, parts[0] == token else {
            send(connection, status: "404 Not Found", body: Data())
            return
        }
        if parts[1] == "job" {
            send(connection, status: "200 OK", body: metadata)
        } else if let chunk = Int(parts[1]), (0..<(pdf.count + chunkSize - 1) / chunkSize).contains(chunk) {
            let start = chunk * chunkSize
            send(connection, status: "200 OK", body: pdf.subdata(in: start..<min(start + chunkSize, pdf.count)))
        } else {
            send(connection, status: "404 Not Found", body: Data())
        }
    }

    private func send(_ connection: NWConnection, status: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
