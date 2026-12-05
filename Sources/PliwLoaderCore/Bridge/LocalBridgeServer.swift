import Foundation
import Network

public struct BridgeHTTPRequest: Sendable {
    public let method: String
    public let path: String
    public let headers: [String: String]
    public let body: Data

    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }

    public static func parse(rawData: Data) -> BridgeHTTPRequest? {
        guard let separator = Data("\r\n\r\n".utf8).firstRange(in: rawData) else { return nil }
        let headerData = rawData[..<separator.lowerBound]
        let bodyData = rawData[separator.upperBound...]
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0])
        let path = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let val = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[key] = val
            }
        }
        return BridgeHTTPRequest(method: method, path: path, headers: headers, body: Data(bodyData))
    }
}

public struct BridgeHTTPResponse: Sendable {
    public let statusCode: Int
    public let statusText: String
    public let headers: [String: String]
    public let body: Data

    public func serialize() -> Data {
        var head = "HTTP/1.1 \(statusCode) \(statusText)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Connection: close\r\n"
        for (k, v) in headers {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"
        var data = Data(head.utf8)
        data.append(body)
        return data
    }
}

private struct EnqueuePayload: Decodable {
    let url: String
    let title: String?
    let filename: String?
    let mode: String?
    let formatId: String?
    let audioFormat: String?
    let headers: [String: String]?
    let cookies: [BrowserCookie]?
    let pageUrl: String?
    let segmentCount: Int?
    let promptUser: Bool?
}

private struct ProbePayload: Decodable {
    let url: String
    let mode: String?
    let headers: [String: String]?
    let cookies: [BrowserCookie]?
}

public final class BridgeRequestHandler: @unchecked Sendable {
    private let queueManager: DownloadQueueManager
    private let appVersion: String

    public init(queueManager: DownloadQueueManager, appVersion: String = "1.0.0") {
        self.queueManager = queueManager
        self.appVersion = appVersion
    }

    public static func isAllowedOrigin(_ origin: String?) -> Bool {
        guard let origin, !origin.isEmpty else { return true }
        return origin.hasPrefix("chrome-extension://") ||
            origin.hasPrefix("moz-extension://") ||
            origin.hasPrefix("http://127.0.0.1") ||
            origin.hasPrefix("http://localhost")
    }

    public func handle(_ request: BridgeHTTPRequest) async -> BridgeHTTPResponse {
        let origin = request.headers["origin"]
        guard Self.isAllowedOrigin(origin) else {
            return jsonResponse(status: 403, text: "Forbidden", payload: ["error": "Origin not allowed"], origin: nil)
        }

        if request.method == "OPTIONS" {
            return BridgeHTTPResponse(
                statusCode: 204,
                statusText: "No Content",
                headers: corsHeaders(for: origin),
                body: Data()
            )
        }

        switch (request.method, request.path) {
        case ("GET", "/v1/health"):
            let activeCount = await MainActor.run { queueManager.activeDownloadCount }
            return jsonResponse(
                status: 200,
                text: "OK",
                payload: [
                    "status": "ok",
                    "app": "PliwLoader",
                    "version": appVersion,
                    "activeCount": activeCount
                ],
                origin: origin
            )

        case ("GET", "/v1/tasks"):
            let tasks = await MainActor.run { Array(queueManager.tasks.prefix(15)) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let body = (try? encoder.encode(tasks)) ?? Data("[]".utf8)
            var headers = corsHeaders(for: origin)
            headers["Content-Type"] = "application/json"
            return BridgeHTTPResponse(statusCode: 200, statusText: "OK", headers: headers, body: body)

        case ("POST", "/v1/enqueue"):
            guard let payload = try? JSONDecoder().decode(EnqueuePayload.self, from: request.body),
                  URL(string: payload.url) != nil else {
                return jsonResponse(status: 400, text: "Bad Request", payload: ["error": "Invalid enqueue payload"], origin: origin)
            }
            let mode = DownloadMode(rawValue: payload.mode ?? "auto") ?? .auto
            let incoming = IncomingDownloadRequest(
                url: payload.url,
                title: payload.title,
                filename: payload.filename,
                mode: mode,
                formatId: payload.formatId,
                audioFormat: payload.audioFormat,
                headers: payload.headers ?? [:],
                cookies: payload.cookies ?? [],
                pageUrl: payload.pageUrl,
                segmentCount: payload.segmentCount
            )
            let created = await MainActor.run {
                queueManager.receiveFromBrowser(incoming, forcePrompt: payload.promptUser)
            }
            if let created {
                return jsonResponse(
                    status: 200,
                    text: "OK",
                    payload: ["status": "queued", "taskId": created.id.uuidString],
                    origin: origin
                )
            } else {
                return jsonResponse(
                    status: 200,
                    text: "OK",
                    payload: ["status": "awaiting_confirmation", "requestId": incoming.id.uuidString],
                    origin: origin
                )
            }

        case ("POST", "/v1/probe"):
            guard let payload = try? JSONDecoder().decode(ProbePayload.self, from: request.body),
                  let url = URL(string: payload.url) else {
                return jsonResponse(status: 400, text: "Bad Request", payload: ["error": "Invalid probe payload"], origin: origin)
            }
            let mode = DownloadMode(rawValue: payload.mode ?? "auto") ?? .auto
            do {
                let probe = try await queueManager.probe(
                    url: url,
                    mode: mode,
                    headers: payload.headers ?? [:],
                    cookies: payload.cookies ?? []
                )
                let defaultDir = await MainActor.run {
                    queueManager.resolvedDestinationDirectory(for: probe.suggestedCategory)
                }
                let formatsArray: [[String: Any]] = (probe.mediaInfo?.formats ?? []).map { opt in
                    var dict: [String: Any] = [
                        "id": opt.id,
                        "label": opt.label,
                        "ext": opt.ext,
                        "isAudioOnly": opt.isAudioOnly
                    ]
                    if let res = opt.resolution { dict["resolution"] = res }
                    if let sz = opt.fileSizeBytes { dict["fileSizeBytes"] = sz }
                    return dict
                }
                var bodyObj: [String: Any] = [
                    "title": probe.suggestedTitle,
                    "filename": probe.suggestedFilename,
                    "mode": probe.suggestedMode.rawValue,
                    "category": probe.suggestedCategory.rawValue,
                    "destinationDir": defaultDir,
                    "formats": formatsArray
                ]
                if let len = probe.fileInfo?.contentLength {
                    bodyObj["contentLength"] = len
                }
                return jsonResponse(
                    status: 200,
                    text: "OK",
                    payload: bodyObj,
                    origin: origin
                )
            } catch {
                return jsonResponse(status: 500, text: "Internal Server Error", payload: ["error": error.localizedDescription], origin: origin)
            }

        default:
            return jsonResponse(status: 404, text: "Not Found", payload: ["error": "Not found"], origin: origin)
        }
    }

    private func corsHeaders(for origin: String?) -> [String: String] {
        var headers: [String: String] = [
            "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
            "Access-Control-Allow-Headers": "Content-Type"
        ]
        if let origin, !origin.isEmpty {
            headers["Access-Control-Allow-Origin"] = origin
        }
        return headers
    }

    private func jsonResponse(status: Int, text: String, payload: [String: Any], origin: String?) -> BridgeHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        var headers = corsHeaders(for: origin)
        headers["Content-Type"] = "application/json"
        return BridgeHTTPResponse(statusCode: status, statusText: text, headers: headers, body: data)
    }
}

public final class LocalBridgeServer: @unchecked Sendable {
    public let port: UInt16
    public let handler: BridgeRequestHandler
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.local.pliw-loader.bridge")
    public private(set) var isRunning: Bool = false

    public init(port: UInt16 = 47821, queueManager: DownloadQueueManager, appVersion: String = "1.0.0") {
        self.port = port
        self.handler = BridgeRequestHandler(queueManager: queueManager, appVersion: appVersion)
    }

    public func start() throws {
        stop()
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "LocalBridgeServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid port \(port)"])
        }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        listener.start(queue: queue)
        self.listener = listener
        self.isRunning = true
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveFullRequest(conn: conn, accumulated: Data())
    }

    private func receiveFullRequest(conn: NWConnection, accumulated: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if error != nil { conn.cancel(); return }
            var next = accumulated
            if let data { next.append(data) }

            if let sep = Data("\r\n\r\n".utf8).firstRange(in: next) {
                let headerText = String(data: next[..<sep.lowerBound], encoding: .utf8) ?? ""
                let expectedBodyLen = Self.parseContentLength(headerText)
                let currentBodyLen = next.count - sep.upperBound
                if currentBodyLen >= expectedBodyLen || isComplete {
                    self.dispatch(rawData: next, conn: conn)
                    return
                }
            }

            if isComplete {
                self.dispatch(rawData: next, conn: conn)
            } else {
                self.receiveFullRequest(conn: conn, accumulated: next)
            }
        }
    }

    private func dispatch(rawData: Data, conn: NWConnection) {
        guard let req = BridgeHTTPRequest.parse(rawData: rawData) else {
            conn.cancel()
            return
        }
        Task {
            let response = await self.handler.handle(req)
            conn.send(content: response.serialize(), completion: .contentProcessed { _ in
                conn.cancel()
            })
        }
    }

    private static func parseContentLength(_ headerText: String) -> Int {
        for line in headerText.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix("content-length:") {
                let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                return Int(val) ?? 0
            }
        }
        return 0
    }
}

private extension Data {
    func firstRange(in data: Data) -> Range<Data.Index>? {
        data.range(of: self)
    }
}
