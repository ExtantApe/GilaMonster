import Foundation
import Network

// The plugin links page for people provisioned on the server. It only listens on this Mac. Whatever carries it
// to the internet has to end in HTTPS on this Mac too, so session cookies can't be read along the way.
// A player signs in on WelcomeWagon's own page (they type /login in game and open the link it sends). This page keeps
// no sign-in of its own: it reads WelcomeWagon's session file on every request (K62, PLAN 2026-11-09 and 2026-11-10).

public struct LinksPageSettings: Codable, Equatable, Sendable {
    public var on = false
    public var port = 8765
    /// What players see, such as https://links.example.com. Requests for any other host are refused.
    public var address = ""
    /// Off until ticked, so a new or private plugin never appears by itself.
    public var shared: Set<String> = []
    public var showPluginVersions = true
    public var showServerVersion = true
    /// Optional, so settings saved before the map existed still read.
    public var map: MapGatewaySettings?
    public init() {}

    /// The address only counts if it's plain https, since the session cookie can't travel any other way.
    public var origin: String? {
        guard let parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/" else { return nil }
        return "https://\(host)\(parts.port.map { ":\($0)" } ?? "")"
    }
    public var portIsUsable: Bool { (1024...65535).contains(port) }
}

/// Everything the page says. The controller fills this from what's been ticked.
public struct LinksPageContent: Equatable, Sendable {
    public struct Plugin: Equatable, Sendable {
        public var name: String
        public var version: String?
        public var link: String?
    }
    public var serverVersion: String?
    public var plugins: [Plugin] = []
    public var showMap = false
}

@MainActor
public final class LinksWeb {
    /// Who a request is from, read from WelcomeWagon's session file. Nothing here is kept between requests.
    public struct Session: Equatable, Sendable {
        public let uuid: String
        public let name: String
        public let since: Date
        public let expires: Date
    }

    public struct Request: Equatable, Sendable {
        public var method: String
        public var path: String
        public var headers: [String: String]
        public var body: Data
    }

    public struct Response: Equatable, Sendable {
        public var status: Int
        public var headers: [String: String] = [:]
        public var body = Data()
    }

    public enum Parsed: Equatable, Sendable {
        case incomplete, bad, ok(Request)
    }

    let paths: ServerPaths
    var settings: () -> LinksPageSettings
    var content: () -> LinksPageContent
    /// Only tests turn this off, because bots can't join an online-mode server.
    var requireOnlineMode = true
    /// Only tests set this, to reach the page without HTTPS.
    var testOrigin: String?

    init(paths: ServerPaths, settings: @escaping () -> LinksPageSettings, content: @escaping () -> LinksPageContent) {
        self.paths = paths
        self.settings = settings
        self.content = content
    }

    // MARK: Reading requests

    /// Limits come first, so a stranger can't make this hold much. Anything unusual is refused rather than guessed at.
    public nonisolated static func parse(_ data: Data) -> Parsed {
        let separator = Data("\r\n\r\n".utf8)
        guard let end = data.range(of: separator) else { return data.count > 8192 ? .bad : .incomplete }
        guard end.lowerBound <= 8192, let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .bad }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2] == "HTTP/1.1" || first[2] == "HTTP/1.0", first[1].hasPrefix("/") else { return .bad }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { return .bad }
            let name = line[..<colon].lowercased()
            guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return .bad }
            // Two of these could mean different things to Caddy and to this.
            if ["host", "content-length", "cookie", "origin"].contains(name), headers[name] != nil { return .bad }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { return .bad }
        var length = 0
        if let text = headers["content-length"] {
            guard let value = Int(text), (0...1024).contains(value) else { return .bad }
            length = value
        }
        let bodyStart = end.upperBound
        guard data.distance(from: bodyStart, to: data.endIndex) >= length else { return .incomplete }
        let body = data[bodyStart..<data.index(bodyStart, offsetBy: length)]
        let path = String(first[1].prefix { $0 != "?" })
        return .ok(Request(method: String(first[0]), path: path, headers: headers, body: Data(body)))
    }

    // MARK: Answering

    public func handle(_ request: Request, now: Date = Date()) -> Response {
        let origin = testOrigin ?? settings().origin
        guard let origin, let separator = origin.range(of: "://"), request.headers["host"]?.lowercased() == String(origin[separator.upperBound...]) else {
            return page(421, "Wrong address", "<p>This page isn't served at that address.</p>")
        }
        switch (request.method, request.path) {
        case ("GET", "/"), ("HEAD", "/"):
            guard let session = session(for: request, now: now) else { return signInHelp() }
            return linksPage(for: session)
        // An older sign-in link may still point here. It only gets directions: the link's secret stays after the #,
        // so the browser never sends it, and WelcomeWagon's one-time file is left for WelcomeWagon's page.
        case ("GET", "/signin"), ("HEAD", "/signin"):
            return signInHelp()
        case (_, "/"), (_, "/signin"):
            var response = page(405, "Not allowed", "<p>That isn't something this page does.</p>")
            response.headers["Allow"] = "GET, HEAD"
            return response
        default:
            return page(404, "Not found", "<p>There's nothing here. <a href=\"/\">Go to the plugin list</a>.</p>")
        }
    }

    public enum MapEntry: Equatable, Sendable {
        case viewer(Session)
        case answer(Response)
    }

    /// The same checks as the plugin page: the right address, a live session, and still allowed on the server.
    public func mapEntry(_ request: Request, now: Date = Date()) -> MapEntry {
        let origin = testOrigin ?? settings().origin
        guard let origin, let separator = origin.range(of: "://"), request.headers["host"]?.lowercased() == String(origin[separator.upperBound...]) else {
            return .answer(page(421, "Wrong address", "<p>This page isn't served at that address.</p>"))
        }
        guard request.method == "GET" || request.method == "HEAD" else {
            var response = page(405, "Not allowed", "<p>The map can only be looked at.</p>")
            response.headers["Allow"] = "GET, HEAD"
            return .answer(response)
        }
        guard let session = session(for: request, now: now) else {
            return .answer(["/map", "/map/", "/map/index.html"].contains(request.path) ? signInHelp() : page(404, "Not found", "<p>Sign in to see the map.</p>"))
        }
        return .viewer(session)
    }

    func mapNotFound() -> Response { page(404, "Not found", "<p>There's nothing here. <a href=\"/map/\">Go to the map</a>.</p>") }

    func noMaps(for session: Session) -> Response {
        page(200, "No maps", "<p>Signed in as \(Self.escape(session.name)). There are no maps for you yet. You see a world's map once you can enter that world in game.</p><p><a href=\"/\">Go to the plugin list</a></p>")
    }

    /// WelcomeWagon's sign-in, read from its session file on every request, so an extension, a revoke or an expiry
    /// counts at once. The file is WelcomeWagon's, so nothing is written here. No file, a file that can't be read
    /// for certain, or someone no longer allowed on the server, all mean nobody.
    private func session(for request: Request, now: Date) -> Session? {
        guard let value = WelcomeWagonSessions.cookieValue(request.headers["cookie"]),
              let found = WelcomeWagonSessions.read(plugins: paths.plugins, cookieValue: value, now: now),
              accessProblem(found.uuid) == nil else { return nil }
        return Session(uuid: found.uuid, name: found.name, since: found.since, expires: found.expires)
    }

    /// Nil means they may see the page. Anything unreadable counts as a no.
    func accessProblem(_ uuid: String) -> String? {
        if requireOnlineMode {
            guard let text = try? String(contentsOf: paths.properties, encoding: .utf8), PropertiesDocument(text).value("online-mode") == "true" else {
                return "online-mode is off"
            }
        }
        guard let allowed = Self.uuids(in: paths.root.appendingPathComponent("whitelist.json")), allowed.contains(uuid.lowercased()) else { return "not on the allowlist" }
        // A server that has never banned anyone may not have this file yet. One it can't make sense of isn't a yes.
        let bans = paths.root.appendingPathComponent("banned-players.json")
        if FileOps.exists(bans) {
            guard let banned = Self.uuids(in: bans), !banned.contains(uuid.lowercased()) else { return "banned" }
        }
        return nil
    }

    private nonisolated static func uuids(in file: URL) -> Set<String>? {
        guard let data = try? Data(contentsOf: file), let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return Set(list.compactMap { ($0["uuid"] as? String)?.lowercased() })
    }

    // MARK: Small pieces

    nonisolated static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }

    private func common(type: String) -> [String: String] {
        [
            "Content-Type": type, "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "same-origin",
            "X-Robots-Tag": "noindex", "Strict-Transport-Security": "max-age=31536000",
            "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; script-src 'none'; form-action 'none'; base-uri 'none'; frame-ancestors 'none'",
        ]
    }

    private func page(_ status: Int, _ title: String, _ html: String) -> Response {
        let body = """
        <!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"><title>\(Self.escape(title))</title><style>\(Self.style)</style></head><body><main><h1>\(Self.escape(title))</h1>\(html)</main></body></html>
        """
        return Response(status: status, headers: common(type: "text/html; charset=utf-8"), body: Data(body.utf8))
    }

    private func signInHelp() -> Response {
        page(200, "Sign in", "<p>This page is for people on this Minecraft server. Sign in on the server's welcome page first: join the server, type <code>/login</code>, and open the link it sends you. Then come back here.</p>")
    }

    private func linksPage(for session: Session) -> Response {
        let shown = content()
        var html = "<p class=\"who\">Signed in as \(Self.escape(session.name)). To sign out, use the server's welcome page.</p>"
        if let version = shown.serverVersion { html += "<p>This server runs \(Self.escape(version)).</p>" }
        if shown.showMap { html += "<p><a href=\"/map/\">Open the map</a></p>" }
        if shown.plugins.isEmpty {
            html += "<p>Nothing has been shared here yet.</p>"
        } else {
            let rows = shown.plugins.map { plugin -> String in
                let link = plugin.link.map { "<a rel=\"noopener noreferrer\" href=\"\(Self.escape($0))\">\(Self.escape(URL(string: $0)?.host ?? $0))</a>" } ?? "<span class=\"muted\">No link yet</span>"
                return "<li><strong>\(Self.escape(plugin.name))</strong>\(plugin.version.map { " <span class=\"muted\">\(Self.escape($0))</span>" } ?? "")<span class=\"go\">\(link)</span></li>"
            }.joined()
            html += "<ul>\(rows)</ul>"
        }
        return page(200, "Plugins", html)
    }

    private static let style = """
    :root{color-scheme:light dark;--ink:#26301f;--bg:#f6f4e8;--card:#fffef6;--line:#dcd9c6;--muted:#66705c;--a:#2e6b1f}
    @media(prefers-color-scheme:dark){:root{--ink:#eceadb;--bg:#1c2018;--card:#262b21;--line:#3b4233;--muted:#a5ad99;--a:#9fd488}}
    body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.5 -apple-system,system-ui,sans-serif}main{max-width:680px;margin:0 auto;padding:32px 20px}
    h1{font-size:28px;margin:0 0 12px}a{color:var(--a)}code{font:15px ui-monospace,monospace}.muted{color:var(--muted)}
    ul{list-style:none;margin:16px 0;padding:0;background:var(--card);border:1px solid var(--line);border-radius:10px}li{display:flex;gap:8px;align-items:baseline;padding:10px 14px;border-top:1px solid var(--line)}li:first-child{border-top:0}.go{margin-left:auto}
    .who{margin-bottom:12px;color:var(--muted)}
    """
}

/// What the listener needs from the server to put BlueMap behind sign-in.
struct MapHooks {
    var on: @MainActor () -> Bool
    var access: @MainActor (String) async -> MapAccess
    var server: @MainActor () -> BlueMapServer
    var root: URL
}

/// Listens on this Mac only. Each connection gets one answer and is closed.
@MainActor
public final class LinksListener {
    private var listener: NWListener?
    private var open = 0
    private let web: LinksWeb
    private let allowed: () -> Bool
    private let queue = DispatchQueue(label: "gilamonster.links")
    /// A map loads many pieces at once, each on its own connection.
    private static let maxConnections = 96
    /// Set when the map is on. Nothing under /map/ is answered otherwise.
    var map: MapHooks?

    private final class Answered: @unchecked Sendable { var yes = false }
    public private(set) var isListening = false
    public var onFailure: ((String) -> Void)?

    init(web: LinksWeb, allowed: @escaping () -> Bool = { true }) {
        self.web = web
        self.allowed = allowed
    }

    public func start(port: Int) throws {
        guard let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else { throw AppError("\(port) isn't a usable port.") }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        let created = try NWListener(using: parameters)
        created.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                switch state {
                case .ready: self?.isListening = true
                case let .failed(error):
                    self?.stop()
                    self?.onFailure?("Port \(port) couldn't be used: \(error.localizedDescription)")
                default: break
                }
            }
        }
        created.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in self?.accept(connection) }
        }
        created.start(queue: queue)
        listener = created
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isListening = false
    }

    private func accept(_ connection: NWConnection) {
        guard listener != nil, open < Self.maxConnections, allowed() else {
            if !allowed() { stop() }
            connection.cancel()
            return
        }
        open += 1
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed: Task { @MainActor [weak self] in self?.open -= 1 }
            default: break
            }
        }
        connection.start(queue: queue)
        // A connection that says nothing doesn't get to sit here. Once answered, a map download may take longer.
        let answered = Answered()
        queue.asyncAfter(deadline: .now() + 10) { if !answered.yes { connection.cancel() } }
        read(connection, Data(), answered)
    }

    private nonisolated func read(_ connection: NWConnection, _ soFar: Data, _ answered: Answered) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, finished, error in
            guard let self, error == nil else { connection.cancel(); return }
            let all = soFar + (data ?? Data())
            switch LinksWeb.parse(all) {
            case .incomplete:
                if finished || all.count > 16384 { connection.cancel() } else { self.read(connection, all, answered) }
            case .bad:
                self.send(LinksWeb.Response(status: 400), head: false, connection)
            case let .ok(request):
                Task { @MainActor [weak self] in
                    guard let self else { connection.cancel(); return }
                    guard self.allowed() else { self.stop(); connection.cancel(); return }
                    if let map = self.map, map.on(), request.path == MapGateway.prefix || request.path.hasPrefix(MapGateway.prefix + "/") {
                        self.queue.async { answered.yes = true }
                        await self.serveMap(request, connection, map)
                        return
                    }
                    let response = self.web.handle(request)
                    self.send(response, head: request.method == "HEAD", connection)
                }
            }
        }
    }

    private func serveMap(_ request: LinksWeb.Request, _ connection: NWConnection, _ map: MapHooks) async {
        let head = request.method == "HEAD"
        guard case let .viewer(session) = web.mapEntry(request) else {
            if case let .answer(response) = web.mapEntry(request) { send(response, head: head, connection) }
            return
        }
        // Only while BlueMap itself can't be reached around this page (K158 audit).
        guard map.server().onlyThisMac else {
            send(LinksWeb.Response(status: 503, headers: ["Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store"], body: Data("The map is off until BlueMap listens only on this Mac.\n".utf8)), head: head, connection)
            return
        }
        let allowed = await map.access(session.uuid).allowed
        switch MapGateway.route(path: request.path, allowed: allowed) {
        case .redirect:
            send(LinksWeb.Response(status: 303, headers: ["Location": "/map/", "Cache-Control": "no-store"]), head: head, connection)
        case .notFound:
            send(web.mapNotFound(), head: head, connection)
        case .settings:
            let server = map.server()
            let root = server.webroot.hasPrefix("/") ? URL(fileURLWithPath: server.webroot) : map.root.appendingPathComponent(server.webroot)
            guard let data = try? Data(contentsOf: root.appendingPathComponent("settings.json")), let filtered = MapGateway.filterSettings(data, allowed: allowed) else {
                send(web.mapNotFound(), head: head, connection)
                return
            }
            send(LinksWeb.Response(status: 200, headers: ["Content-Type": "application/json", "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"], body: filtered), head: head, connection)
        case let .forward(path):
            if allowed.isEmpty, path == "/" || path == "/index.html" {
                send(web.noMaps(for: session), head: head, connection)
                return
            }
            let web = self.web
            let pipe = MapPipe(client: connection, port: map.server().port, queue: queue) {
                guard case let .viewer(still) = web.mapEntry(request), still.uuid == session.uuid else { return false }
                return MapGateway.route(path: request.path, allowed: await map.access(still.uuid).allowed) != .notFound
            }
            pipe.run(request: MapGateway.upstreamRequest(method: request.method, path: path, port: map.server().port, headers: request.headers)) { [weak self] in
                self?.send(LinksWeb.Response(status: 502, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data("The map isn't running right now.\n".utf8)), head: head, connection)
            }
        }
    }

    private nonisolated func send(_ response: LinksWeb.Response, head: Bool, _ connection: NWConnection) {
        let reason = [200: "OK", 303: "See Other", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 421: "Misdirected Request", 502: "Bad Gateway"][response.status] ?? "Error"
        var text = "HTTP/1.1 \(response.status) \(reason)\r\nConnection: close\r\nContent-Length: \(response.body.count)\r\n"
        for (name, value) in response.headers.sorted(by: { $0.key < $1.key }) { text += "\(name): \(value)\r\n" }
        text += "\r\n"
        let bytes = Data(text.utf8) + (head ? Data() : response.body)
        connection.send(content: bytes, completion: .contentProcessed { _ in connection.cancel() })
    }
}

extension ServerController {
    private var savedPage: URL { paths.meta.appendingPathComponent("links-page.json") }

    public var linksPageSettings: LinksPageSettings {
        get { JSONStore.load(savedPage, defaults: LinksPageSettings()) }
        set { try? JSONStore.save(newValue, to: savedPage) }
    }

    /// Only what's ticked, and only the fields switched on. Suggestions are never included.
    public var linksPageContent: LinksPageContent {
        let current = linksPageSettings
        var out = LinksPageContent(serverVersion: current.showServerVersion ? profile.software.label : nil)
        out.showMap = current.map?.on == true
        out.plugins = pluginLinkRows.filter { current.shared.contains($0.key) }.map {
            .init(name: $0.name, version: current.showPluginVersions && !$0.version.isEmpty ? $0.version : nil, link: $0.link?.url)
        }
        return out
    }

    public var linksPageProblem: String? {
        let current = linksPageSettings
        if current.origin == nil { return "Enter the page's address first. It has to start with https://." }
        if !current.portIsUsable { return "The port has to be between 1024 and 65535." }
        return nil
    }

    public var hasWelcomeWagon: Bool { plugins.contains { $0.enabled && $0.key == "welcomewagon" } }

    public var onlineModeIsOn: Bool {
        guard let text = try? String(contentsOf: paths.properties, encoding: .utf8) else { return false }
        return PropertiesDocument(text).value("online-mode") == "true"
    }

    public func startLinksPage() throws {
        guard !AppMode.isSnapshot else { return }
        stopLinksPage()
        guard Modules.shared.isOn(.links) else { throw AppError("Plugin links is switched off in Settings.") }
        if let problem = linksPageProblem { throw AppError(problem) }
        let web = linksWeb ?? LinksWeb(paths: paths, settings: { [weak self] in self?.linksPageSettings ?? LinksPageSettings() }, content: { [weak self] in self?.linksPageContent ?? LinksPageContent() })
        let listener = LinksListener(web: web, allowed: { Modules.shared.isOn(.links) })
        listener.map = MapHooks(
            on: { [weak self] in self?.linksPageSettings.map?.on == true },
            access: { [weak self] uuid in await self?.mapAccess(uuid: uuid) ?? .problem("The server is gone.") },
            server: { [weak self] in self?.blueMapServer ?? BlueMapServer() },
            root: paths.root)
        listener.onFailure = { [weak self] message in
            self?.linksPageError = message
            self?.linksListener = nil
        }
        try listener.start(port: linksPageSettings.port)
        linksWeb = web
        linksListener = listener
        linksPageError = nil
    }

    /// The page can't be reached while it's off. Sessions are WelcomeWagon's, so turning it off signs nobody out.
    public func stopLinksPage() {
        linksListener?.stop()
        linksListener = nil
    }
}
