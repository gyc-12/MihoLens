import Foundation

struct ConnectionsSnapshot: Decodable, Equatable {
    let connections: [ConnectionSummary]
    var totalCount: Int { self.connections.count }

    private enum CodingKeys: String, CodingKey {
        case connections
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.connections = try container.decodeNil(forKey: .connections)
            ? [] : container.decode([ConnectionSummary].self, forKey: .connections)
    }
}

struct ClosedConnectionRecord: Identifiable, Equatable {
    let id = UUID()
    let summary: ConnectionSummary
    let closedAt: Date
}

enum ConnectionScope {
    case group(String), process(String), host(String)

    func matchingIDs(in connections: [ConnectionSummary]) -> [String] {
        connections.compactMap { connection in
            let matches: Bool = switch self {
            case let .group(name): connection.chains?.contains(name) == true
            case let .process(name): connection.metadata?.process.trimmedNonEmpty == name
            case let .host(host): connection.metadata?.host.trimmedNonEmpty?.caseInsensitiveCompare(host) == .orderedSame
            }
            return matches ? connection.id : nil
        }
    }
}

struct ConnectionSummary: Codable, Equatable, Identifiable {
    let id: String
    let upload: Int64?
    let download: Int64?
    let start: String?
    let startTimestamp: TimeInterval?
    let rule: String?
    let rulePayload: String?
    let chains: [String]?
    let metadata: ConnectionMetadata?

    private enum CodingKeys: String, CodingKey {
        case id
        case upload
        case download
        case start
        case rule
        case rulePayload
        case chains
        case metadata
    }

    static func parseTimestamp(_ start: String?) -> TimeInterval? {
        guard let value = start?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        return ValueFormatter.parseISO8601Date(value)?.timeIntervalSince1970
    }

    init(
        id: String,
        upload: Int64?,
        download: Int64?,
        start: String?,
        rule: String?,
        rulePayload: String?,
        chains: [String]?,
        metadata: ConnectionMetadata?)
    {
        self.id = id
        self.upload = upload
        self.download = download
        self.start = start
        self.startTimestamp = Self.parseTimestamp(start)
        self.rule = rule
        self.rulePayload = rulePayload
        self.chains = chains
        self.metadata = metadata
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let dynamic = try decoder.container(keyedBy: ConnectionAnyCodingKey.self)

        self.id = try container.decode(String.self, forKey: .id)
        self.upload = try container.decodeIfPresent(Int64.self, forKey: .upload)
        self.download = try container.decodeIfPresent(Int64.self, forKey: .download)
        self.start = try container.decodeIfPresent(String.self, forKey: .start)
        self.startTimestamp = Self.parseTimestamp(self.start)
        self.rule = try container.decodeIfPresent(String.self, forKey: .rule)
        self.metadata = try container.decodeIfPresent(ConnectionMetadata.self, forKey: .metadata)
        self.rulePayload = ConnectionAnyCodingKey.decodeString(
            in: dynamic,
            keys: ["rulePayload", "rule_payload", "rulepayload", "payload"])
        self.chains = ConnectionAnyCodingKey.decodeStringArray(in: dynamic, keys: ["chains", "chain"])
    }
}

struct ConnectionMetadata: Codable, Equatable {
    let network: String?
    let sourceIP: String?
    let destinationIP: String?
    let host: String?
    let process: String?
    let processPath: String?
    let sourcePort: String?
    let destinationPort: String?
    let dnsMode: String?
    let sniffHost: String?
    let inboundName: String?

    private enum CodingKeys: String, CodingKey {
        case network
        case sourceIP
        case destinationIP
        case host
        case process, processPath, sourcePort, destinationPort, dnsMode, sniffHost, inboundName
    }

    init(network: String?, sourceIP: String?, destinationIP: String?, host: String?,
         process: String? = nil, processPath: String? = nil, sourcePort: String? = nil,
         destinationPort: String? = nil, dnsMode: String? = nil, sniffHost: String? = nil, inboundName: String? = nil) {
        self.network = network
        self.sourceIP = sourceIP
        self.destinationIP = destinationIP
        self.host = host
        self.process = process
        self.processPath = processPath
        self.sourcePort = sourcePort
        self.destinationPort = destinationPort
        self.dnsMode = dnsMode
        self.sniffHost = sniffHost
        self.inboundName = inboundName
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let dynamic = try decoder.container(keyedBy: ConnectionAnyCodingKey.self)

        self.network = try container.decodeIfPresent(String.self, forKey: .network).trimmedNonEmpty
            ?? ConnectionAnyCodingKey.decodeString(in: dynamic, keys: ["networkType", "type"])
        self.sourceIP = try container.decodeIfPresent(String.self, forKey: .sourceIP).trimmedNonEmpty
            ?? ConnectionAnyCodingKey.decodeString(in: dynamic, keys: ["source_ip", "source", "clientIP"])
        self.destinationIP = try container.decodeIfPresent(String.self, forKey: .destinationIP).trimmedNonEmpty
            ?? ConnectionAnyCodingKey.decodeString(
                in: dynamic,
                keys: ["destination_ip", "destination", "remoteIP", "remoteAddress"])
        self.host = try container.decodeIfPresent(String.self, forKey: .host).trimmedNonEmpty
            ?? ConnectionAnyCodingKey.decodeString(in: dynamic, keys: ["destinationHost", "remoteHost", "addr"])
        self.process = container.decodeFlexibleString(forKey: .process)
        self.processPath = container.decodeFlexibleString(forKey: .processPath)
        self.sourcePort = container.decodeFlexibleString(forKey: .sourcePort)
        self.destinationPort = container.decodeFlexibleString(forKey: .destinationPort)
        self.dnsMode = container.decodeFlexibleString(forKey: .dnsMode)
        self.sniffHost = container.decodeFlexibleString(forKey: .sniffHost)
        self.inboundName = container.decodeFlexibleString(forKey: .inboundName)
    }
}

private struct ConnectionAnyCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = "\(intValue)"
        self.intValue = intValue
    }

    static func decodeString(
        in container: KeyedDecodingContainer<ConnectionAnyCodingKey>,
        keys: [String]) -> String?
    {
        for keyName in keys {
            guard let key = ConnectionAnyCodingKey(stringValue: keyName),
                  let value = container.decodeFlexibleString(forKey: key)
            else { continue }
            return value
        }
        return nil
    }

    static func decodeStringArray(
        in container: KeyedDecodingContainer<ConnectionAnyCodingKey>,
        keys: [String]) -> [String]?
    {
        for keyName in keys {
            guard let key = ConnectionAnyCodingKey(stringValue: keyName) else { continue }

            if let rawValues = try? container.decodeIfPresent([String].self, forKey: key) {
                let values = rawValues.compactMap(\.trimmedNonEmpty)
                if !values.isEmpty {
                    return values
                }
            }

            if let rawValue = try? container.decodeIfPresent(String.self, forKey: key),
               let value = rawValue.trimmedNonEmpty
            {
                return [value]
            }
        }
        return nil
    }
}
