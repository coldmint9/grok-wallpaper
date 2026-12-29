import Foundation
import Network

struct XInteractionPayload: Decodable { let event: String }

struct EnabledPayload: Decodable { let enabled: Bool }

struct ModePayload: Decodable {
    let layered: Bool
}

struct EnvironmentUpdatePayload: Codable {
    let sky_mode: String?
    let weather: String?
    let interior_lighting: String?
}

struct PackActivationPayload: Codable {
    let slug: String?
    let path: String?
}

struct BGMControlPayload: Codable {
    let action: String
    let path: String?
    let volume: Double?
}

struct ControlError: LocalizedError {
    let message: String
    let status: String

    init(_ message: String, status: String = "422 Unprocessable Entity") {
        self.message = message
        self.status = status
    }

    var errorDescription: String? { message }
}

/// Native Network.framework HTTP/1.1 listener on 127.0.0.1:4789.
final class AgentEventServer {
    private let port: UInt16
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "agent.live.wallpaper.http", qos: .utility)
    private let maxRequestBytes = 1_048_576

    var onXInteraction: ((String) async -> Void)?
    var onPet: ((PetCommand?) async throws -> [String: Any])?
    var onEvent: ((AgentEventPayload) async -> String?)?
    var onEnvironmentUpdate: ((EnvironmentUpdatePayload) async -> [String: Any])?
    var onWallpaper: ((Bool) async throws -> [String: Any])?
    var onAudio: ((Bool) async throws -> [String: Any])?
    var onMode: ((Bool) async throws -> [String: Any])?
    var onSnapshot: (() async throws -> String)?
    var onStatusQuery: (() async -> [String: Any])?
    var onListPacks: (() async -> [String: Any])?
    var onActivatePack: ((PackActivationPayload) async throws -> [String: Any])?
    var onBGM: ((BGMControlPayload) async throws -> [String: Any])?

    init(port: UInt16 = 4789) {
        self.port = port
    }

    func start() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
            params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            listener.stateUpdateHandler = { state in
                if case .failed(let err) = state {
                    NSLog("[AgentEventServer] Listener failed: %@", err.localizedDescription)
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            NSLog("[AgentEventServer] Failed to bind port %d: %@", port, error.localizedDescription)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receive(conn, buffer: Data())
        queue.asyncAfter(deadline: .now() + 15) { [weak conn] in
            conn?.cancel()
        }
    }

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else {
                conn.cancel()
                return
            }
            var accumulated = buffer
            if let data = data {
                accumulated.append(data)
            }
            if accumulated.count > self.maxRequestBytes {
                self.sendJSON(connection: conn, status: "413 Payload Too Large", body: ["ok": false, "error": "request_too_large"])
                return
            }

            let separator = Data([13, 10, 13, 10])
            if let range = accumulated.range(of: separator) {
                let headerData = Data(accumulated[..<range.lowerBound])
                guard let header = String(data: headerData, encoding: .utf8) else {
                    self.sendJSON(connection: conn, status: "400 Bad Request", body: ["ok": false, "error": "invalid_headers"])
                    return
                }
                let lines = header.components(separatedBy: "\r\n")
                let requestLine = (lines.first ?? "").components(separatedBy: " ")
                guard requestLine.count == 3 else {
                    self.sendJSON(connection: conn, status: "400 Bad Request", body: ["ok": false, "error": "invalid_request"])
                    return
                }

                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else {
                        self.sendJSON(connection: conn, status: "400 Bad Request", body: ["ok": false, "error": "invalid_headers"])
                        return
                    }
                    let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                    let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    guard headers[key] == nil else {
                        self.sendJSON(connection: conn, status: "400 Bad Request", body: ["ok": false, "error": "duplicate_header"])
                        return
                    }
                    headers[key] = value
                }

                let method = requestLine[0].uppercased()
                let path = requestLine[1].components(separatedBy: "?").first ?? "/"
                // Allow extension service workers only on the pet bridge endpoint.
                let extensionOrigin: String? = {
                    guard let origin = headers["origin"],
                          origin.range(of: "^(chrome-extension|moz-extension|safari-web-extension)://[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
                    else { return nil }
                    return origin
                }()
                if let origin = headers["origin"],
                   !((method == "POST" || method == "OPTIONS") && path == "/x-interaction" && extensionOrigin != nil) {
                    self.sendJSON(connection: conn, status: "403 Forbidden", body: ["ok": false, "error": "browser_origin_not_allowed"])
                    return
                }
                if let host = headers["host"]?.lowercased() {
                    let allowed = [
                        "127.0.0.1", "localhost",
                        "127.0.0.1:\(self.port)", "localhost:\(self.port)"
                    ]
                    guard allowed.contains(host) else {
                        self.sendJSON(connection: conn, status: "403 Forbidden", body: ["ok": false, "error": "invalid_host"])
                        return
                    }
                }
                if headers["transfer-encoding"] != nil {
                    self.sendJSON(connection: conn, status: "400 Bad Request", body: ["ok": false, "error": "unsupported_transfer_encoding"])
                    return
                }

                let lengthString = headers["content-length"] ?? "0"
                guard !lengthString.isEmpty,
                      lengthString.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
                      let length = Int(lengthString), length >= 0 else {
                    self.sendJSON(connection: conn, status: "400 Bad Request", body: ["ok": false, "error": "invalid_content_length"])
                    return
                }
                guard length <= self.maxRequestBytes else {
                    self.sendJSON(connection: conn, status: "413 Payload Too Large", body: ["ok": false, "error": "request_too_large"])
                    return
                }
                let body = Data(accumulated[range.upperBound...])
                if body.count >= length {
                    self.processHTTPRequest(method: method, path: path, bodyData: Data(body.prefix(length)), connection: conn)
                    return
                }
            }

            if isComplete || error != nil {
                if accumulated.isEmpty {
                    conn.cancel()
                } else {
                    self.sendJSON(connection: conn, status: "400 Bad Request", body: ["ok": false, "error": "incomplete_request"])
                }
                return
            }
            self.receive(conn, buffer: accumulated)
        }
    }

    private func processHTTPRequest(method: String, path: String, bodyData: Data, connection: NWConnection) {
        Task {
            do {
                switch (method, path) {
                case ("GET", "/health"), ("GET", "/state"), ("GET", "/status"):
                    let info = (await self.onStatusQuery?()) ?? ["ok": true]
                    self.sendJSON(connection: connection, status: "200 OK", body: info)

                case ("OPTIONS", "/x-interaction"):
                    self.sendJSON(connection: connection, status: "204 No Content", body: [:], cors: true)

                case ("POST", "/x-interaction"):
                    let payload = try self.decode(XInteractionPayload.self, from: bodyData)
                    guard let handler = self.onXInteraction else { throw self.unavailable() }
                    await handler(payload.event)
                    self.sendJSON(connection: connection, status: "200 OK", body: ["ok": true], cors: true)

                case ("GET", "/pet"), ("POST", "/pet"):
                    guard let handler = self.onPet else { throw self.unavailable() }
                    let command = method == "POST" ? try self.decode(PetCommand.self, from: bodyData) : nil
                    let result = try await handler(command)
                    self.sendJSON(connection: connection, status: "200 OK", body: result)

                case ("POST", "/wallpaper"), ("POST", "/audio"):
                    let payload = try self.decode(EnabledPayload.self, from: bodyData)
                    guard let handler = path == "/wallpaper" ? self.onWallpaper : self.onAudio else {
                        throw self.unavailable()
                    }
                    let result = try await handler(payload.enabled)
                    self.sendJSON(connection: connection, status: "200 OK", body: result)

                case ("POST", "/mode"):
                    let payload = try self.decode(ModePayload.self, from: bodyData)
                    guard let handler = self.onMode else { throw self.unavailable() }
                    let result = try await handler(payload.layered)
                    self.sendJSON(connection: connection, status: "200 OK", body: result)

                case ("POST", "/snapshot"):
                    guard let handler = self.onSnapshot else { throw self.unavailable() }
                    let path = try await handler()
                    self.sendJSON(connection: connection, status: "200 OK", body: ["ok": true, "path": path])

                case ("POST", "/event"):
                    let payload = try self.decode(AgentEventPayload.self, from: bodyData)
                    if let applied = await self.onEvent?(payload) {
                        self.sendJSON(connection: connection, status: "200 OK", body: ["ok": true, "state": applied])
                    } else {
                        self.sendJSON(connection: connection, status: "422 Unprocessable Entity", body: ["ok": false, "error": "unknown_state"])
                    }

                case ("POST", "/environment"):
                    let payload = try self.decode(EnvironmentUpdatePayload.self, from: bodyData)
                    guard let handler = self.onEnvironmentUpdate else { throw self.unavailable() }
                    let result = await handler(payload)
                    self.sendJSON(connection: connection, status: "200 OK", body: result)

                case ("GET", "/packs"):
                    guard let handler = self.onListPacks else { throw self.unavailable() }
                    let result = await handler()
                    self.sendJSON(connection: connection, status: "200 OK", body: result)

                case ("POST", "/packs/activate"):
                    let payload = try self.decode(PackActivationPayload.self, from: bodyData)
                    guard let handler = self.onActivatePack else { throw self.unavailable() }
                    let result = try await handler(payload)
                    self.sendJSON(connection: connection, status: "200 OK", body: result)

                case ("POST", "/bgm"):
                    let payload = try self.decode(BGMControlPayload.self, from: bodyData)
                    guard let handler = self.onBGM else { throw self.unavailable() }
                    let result = try await handler(payload)
                    self.sendJSON(connection: connection, status: "200 OK", body: result)

                default:
                    self.sendJSON(connection: connection, status: "404 Not Found", body: ["ok": false, "error": "not_found"])
                }
            } catch let error as ControlError {
                self.sendJSON(connection: connection, status: error.status, body: ["ok": false, "error": error.message])
            } catch {
                self.sendJSON(connection: connection, status: "422 Unprocessable Entity", body: ["ok": false, "error": error.localizedDescription])
            }
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw ControlError("invalid_json", status: "400 Bad Request")
        }
    }

    private func unavailable() -> ControlError {
        ControlError("app_unavailable", status: "503 Service Unavailable")
    }

    private func sendJSON(connection: NWConnection, status: String, body: [String: Any], cors: Bool = false) {
        let noBody = status.hasPrefix("204")
        let jsonData = noBody ? Data() : ((try? JSONSerialization.data(withJSONObject: body, options: [])) ?? Data("{}".utf8))
        let corsHeaders = cors
            ? "Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type\r\nAccess-Control-Allow-Private-Network: true\r\n"
            : ""
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(jsonData.count)\r\n\(corsHeaders)Connection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(jsonData)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
