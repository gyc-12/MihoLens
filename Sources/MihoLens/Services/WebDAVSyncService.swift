import Foundation
import Security

enum WebDAVError: Error, Equatable {
    case address, directory, credential, invalidList, invalidBackup, size, version, fileName, empty, conflict
    case status(Int), missingLocal(String), recovery(String)
}

struct WebDAVSettings: Equatable, Sendable {
    var serverURL = ""
    var remoteDirectory = "MihoLens"
    var username = ""

    func baseURL() throws -> URL {
        guard var parts = URLComponents(string: serverURL.trimmed), ["https", "http"].contains(parts.scheme?.lowercased()),
              parts.host?.trimmedNonEmpty != nil, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !parts.path.components(separatedBy: "/").contains(".."), !username.contains(":") else { throw WebDAVError.address }
        if !parts.percentEncodedPath.hasSuffix("/") {
            parts.percentEncodedPath += "/"
        }
        guard let url = parts.url else { throw WebDAVError.address }
        return url
    }

    func directories() throws -> [URL] {
        var current = try baseURL()
        return try remoteDirectory.trimmed.components(separatedBy: "/").map { part in
            guard !part.isEmpty, part != ".", !part.contains(".."), !part.contains("%"), !part.contains("\\"),
                  part.rangeOfCharacter(from: .controlCharacters) == nil else { throw WebDAVError.directory }
            current = current.appendingPathComponent(part, isDirectory: true)
            return current
        }
    }

    func keychainAccount() throws -> String { try baseURL().absoluteString + "\n" + username }

    init(defaults: UserDefaults) {
        serverURL = defaults.string(forKey: "miholens.webdav.serverURL") ?? ""
        remoteDirectory = defaults.string(forKey: "miholens.webdav.directory") ?? "MihoLens"
        username = defaults.string(forKey: "miholens.webdav.username") ?? ""
    }

    init(serverURL: String, remoteDirectory: String = "MihoLens", username: String = "") {
        self.serverURL = serverURL; self.remoteDirectory = remoteDirectory; self.username = username
    }

    func save(to defaults: UserDefaults) throws {
        _ = try directories()
        defaults.set(serverURL.trimmed, forKey: "miholens.webdav.serverURL")
        defaults.set(remoteDirectory.trimmed, forKey: "miholens.webdav.directory")
        defaults.set(username, forKey: "miholens.webdav.username")
    }
}

protocol WebDAVPasswordStore: Sendable {
    func read(account: String) throws -> String
    func save(_ password: String, account: String) throws
}

struct WebDAVKeychain: WebDAVPasswordStore {
    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.github.gyc-12.MihoLens.webdav",
         kSecAttrAccount as String: account]
    }

    func read(account: String) throws -> String {
        var lookup = query(account)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var object: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &object)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = object as? Data, let password = String(data: data, encoding: .utf8) else { throw WebDAVError.credential }
        return password
    }

    func save(_ password: String, account: String) throws {
        let lookup = query(account)
        if password.isEmpty {
            let status = SecItemDelete(lookup as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw WebDAVError.credential }
            return
        }
        let value = [kSecValueData as String: Data(password.utf8)]
        let status = SecItemUpdate(lookup as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var item = lookup.merging(value) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw WebDAVError.credential }
        } else if status != errSecSuccess { throw WebDAVError.credential }
    }
}

protocol WebDAVTransport: Sendable {
    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse)
}

private final class WebDAVRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct WebDAVURLTransport: WebDAVTransport {
    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil; config.urlCache = nil; config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15; config.timeoutIntervalForResource = 90
        let session = URLSession(configuration: config, delegate: WebDAVRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw WebDAVError.invalidList }
        guard response.expectedContentLength <= Int64(limit) else { throw WebDAVError.size }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw WebDAVError.size }
            data.append(byte)
        }
        return (data, http)
    }
}

struct WebDAVRemoteBackup: Identifiable, Equatable, Sendable {
    let name: String
    let bytes: Int?
    let modified: Date?
    var id: String { name }
}

struct WebDAVSyncService: Sendable {
    var transport: any WebDAVTransport = WebDAVURLTransport()
    var passwords: any WebDAVPasswordStore = WebDAVKeychain()

    func configure(_ settings: WebDAVSettings, password: String, defaults: UserDefaults) throws {
        _ = try settings.directories()
        try passwords.save(password, account: settings.keychainAccount())
        try settings.save(to: defaults)
    }

    private func request(_ method: String, url: URL, settings: WebDAVSettings, password: String,
                         body: Data? = nil, headers: [String: String] = [:], limit: Int = 64 * 1024,
                         accepting: Set<Int>) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method; req.httpBody = body
        req.allHTTPHeaderFields = headers
        if !settings.username.isEmpty || !password.isEmpty {
            let token = Data("\(settings.username):\(password)".utf8).base64EncodedString()
            req.setValue("Basic " + token, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await transport.send(req, limit: limit)
        guard accepting.contains(response.statusCode) else { throw WebDAVError.status(response.statusCode) }
        guard data.count <= limit else { throw WebDAVError.size }
        return data
    }

    private func collection(_ settings: WebDAVSettings, password: String, create: Bool) async throws -> URL {
        let dirs = try settings.directories()
        if create {
            for url in dirs {
                _ = try await request("MKCOL", url: url, settings: settings, password: password, accepting: [200, 201, 204, 301, 405])
            }
        }
        guard let url = dirs.last else { throw WebDAVError.directory }
        return url
    }

    func list(_ settings: WebDAVSettings, password: String) async throws -> [WebDAVRemoteBackup] {
        let url = try await collection(settings, password: password, create: false)
        let body = Data(#"<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>"#.utf8)
        let data = try await request("PROPFIND", url: url, settings: settings, password: password, body: body,
                                     headers: ["Depth": "1", "Content-Type": "application/xml; charset=utf-8"],
                                     limit: 2 * 1024 * 1024, accepting: [207])
        return try WebDAVListingParser().parse(data, collection: url)
    }

    func upload(_ backup: WebDAVBackup, settings: WebDAVSettings, password: String) async throws {
        let data = try backup.encoded()
        let url = try await collection(settings, password: password, create: true).appendingPathComponent(backup.remoteName)
        _ = try await request("PUT", url: url, settings: settings, password: password, body: data,
                              headers: ["Content-Type": "application/json", "If-None-Match": "*"], accepting: [200, 201, 204])
    }

    func download(_ remote: WebDAVRemoteBackup, settings: WebDAVSettings, password: String) async throws -> WebDAVBackup {
        guard WebDAVBackup.isBackupName(remote.name) else { throw WebDAVError.fileName }
        if let size = remote.bytes, size > WebDAVBackup.maxArchiveBytes { throw WebDAVError.size }
        let url = try await collection(settings, password: password, create: false).appendingPathComponent(remote.name)
        let data = try await request("GET", url: url, settings: settings, password: password,
                                     limit: WebDAVBackup.maxArchiveBytes, accepting: [200])
        return try WebDAVBackup.decode(data)
    }
}

private final class WebDAVListingParser: NSObject, XMLParserDelegate {
    private struct Properties { var size: Int?; var date: Date?; var collection = false }
    private var rows: [WebDAVRemoteBackup] = []
    private var stack: [String] = [], text = "", href = "", status = ""
    private var current = Properties(), accepted = Properties()
    private var hasProps = false, validRoot = false
    private var base: URL!
    private let dates: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"; return f
    }()

    func parse(_ data: Data, collection: URL) throws -> [WebDAVRemoteBackup] {
        guard let xml = String(data: data, encoding: .utf8), !xml.localizedCaseInsensitiveContains("<!DOCTYPE") else { throw WebDAVError.invalidList }
        base = collection
        let parser = XMLParser(data: data); parser.shouldProcessNamespaces = true; parser.shouldResolveExternalEntities = false; parser.delegate = self
        guard parser.parse(), validRoot else { throw WebDAVError.invalidList }
        var seen = Set<String>()
        return rows.filter { seen.insert($0.name).inserted }.sorted { $0.name > $1.name }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI uri: String?, qualifiedName: String?, attributes: [String: String]) {
        stack.append(uri == "DAV:" ? name : ""); text = ""
        if stack == ["multistatus"] { validRoot = true }
        if stack == ["multistatus", "response"] { href = ""; accepted = Properties(); hasProps = false }
        if stack.suffix(2) == ["response", "propstat"] { current = Properties(); status = "" }
        if stack.suffix(2) == ["resourcetype", "collection"] { current.collection = true }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { _ = stack.popLast(); text = "" }
        let path = Array(stack.suffix(2)), value = text.trimmed
        switch path {
        case ["response", "href"]: href = value
        case ["propstat", "status"]: status = value.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        case ["prop", "getcontentlength"]: current.size = Int(value)
        case ["prop", "getlastmodified"]: current.date = dates.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        case ["response", "propstat"] where status == "200":
            hasProps = true; accepted.size = current.size ?? accepted.size; accepted.date = current.date ?? accepted.date
            accepted.collection = accepted.collection || current.collection
        case ["multistatus", "response"]:
            guard hasProps, !accepted.collection, let url = URL(string: href, relativeTo: base)?.absoluteURL,
                  url.scheme?.lowercased() == base.scheme?.lowercased(), url.host?.lowercased() == base.host?.lowercased(),
                  url.port == base.port, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  WebDAVBackup.isBackupName(url.lastPathComponent),
                  url.path == base.appendingPathComponent(url.lastPathComponent).path else { return }
            rows.append(.init(name: url.lastPathComponent, bytes: accepted.size, modified: accepted.date))
        default: break
        }
    }
}
