import Foundation

enum ProxyDelayHistory {
    static let limit = 4
}

struct ProxyGroupsResponse: Decodable, Equatable {
    let proxies: [String: ProxyGroup]
}

struct ProxyGroup: Decodable, Equatable {
    let name: String
    let type: String?
    let now: String?
    let fixed: String?
    let reportsFixed: Bool
    var isAutomaticGroup: Bool { ["urltest", "url-test", "fallback"].contains(type?.lowercased() ?? "") }
    let all: [String]
    let testUrl: String?
    let timeout: Int?
    let icon: String?
    let hidden: Bool?
    let dialerProxy: String?
    let latencyHistory: [ProxyLatencySample]
    var delayHistory: [Int] { self.latencyHistory.map(\.delay) }
    let interval: Int?
    let lazy: Bool?

    init(
        name: String,
        type: String? = nil,
        now: String? = nil,
        fixed: String? = nil,
        reportsFixed: Bool = false,
        all: [String],
        testUrl: String? = nil,
        timeout: Int? = nil,
        icon: String? = nil,
        hidden: Bool? = nil,
        dialerProxy: String? = nil,
        delayHistory: [Int] = [],
        latencyHistory: [ProxyLatencySample]? = nil,
        interval: Int? = nil,
        lazy: Bool? = nil)
    {
        self.name = name
        self.type = type
        self.now = now
        self.fixed = fixed.trimmedNonEmpty
        self.reportsFixed = reportsFixed || fixed != nil
        self.all = all
        self.testUrl = testUrl.trimmedNonEmpty
        self.timeout = timeout.positiveOrNil
        self.icon = icon.trimmedNonEmpty
        self.hidden = hidden
        self.dialerProxy = dialerProxy.trimmedNonEmpty
        self.latencyHistory = latencyHistory ?? delayHistory.map { ProxyLatencySample(delay: $0) }
        self.interval = interval
        self.lazy = lazy
    }

    func replacingHidden(_ hidden: Bool) -> Self {
        Self(name: self.name, type: self.type, now: self.now, fixed: self.fixed, reportsFixed: self.reportsFixed, all: self.all, testUrl: self.testUrl,
             timeout: self.timeout, icon: self.icon, hidden: hidden, dialerProxy: self.dialerProxy,
             latencyHistory: self.latencyHistory, interval: self.interval, lazy: self.lazy)
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case type
        case now
        case fixed
        case all
        case testUrl
        case timeout
        case icon
        case hidden
        case dialerProxy = "dialer-proxy"
        case history
        case interval, lazy
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Unknown"
        self.type = try container.decodeIfPresent(String.self, forKey: .type)
        self.now = try container.decodeIfPresent(String.self, forKey: .now)
        let fixed = try container.decodeIfPresent(String.self, forKey: .fixed)
        self.fixed = fixed.trimmedNonEmpty
        self.reportsFixed = fixed != nil
        self.all = try container.decodeIfPresent([String].self, forKey: .all) ?? []
        self.testUrl = try container.decodeIfPresent(String.self, forKey: .testUrl).trimmedNonEmpty
        self.timeout = container.decodeFlexibleInt(forKey: .timeout).positiveOrNil
        self.icon = try container.decodeIfPresent(String.self, forKey: .icon).trimmedNonEmpty
        self.hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden)
        self.dialerProxy = try container.decodeIfPresent(String.self, forKey: .dialerProxy).trimmedNonEmpty
        self.latencyHistory = container.decodeLatencyHistory(forKey: .history)
        self.interval = container.decodeFlexibleInt(forKey: .interval).positiveOrNil
        self.lazy = container.decodeFlexibleBool(forKey: .lazy)
    }
}

struct ConfigSnapshot: Codable, Equatable {
    struct TunConfig: Codable, Equatable {
        let enable: Bool?
        let stack: String?

        private enum CodingKeys: String, CodingKey {
            case enable
            case stack
        }

        init(enable: Bool?, stack: String?) {
            self.enable = enable
            self.stack = stack
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.enable = container.decodeFlexibleBool(forKey: .enable)
            self.stack = container.decodeFlexibleString(forKey: .stack)
        }
    }

    let allowLan: Bool?
    let mode: String?
    let logLevel: String?
    let ipv6: Bool?
    let tcpConcurrent: Bool?
    let findProcessMode: String?
    let port: Int?
    let socksPort: Int?
    let redirPort: Int?
    let tproxyPort: Int?
    let mixedPort: Int?
    let tun: TunConfig?
    let externalController: String?
    let externalUIURL: String?
    let externalUIName: String?

    var tunEnabled: Bool? {
        self.tun?.enable
    }

    private enum CodingKeys: String, CodingKey {
        case allowLan = "allow-lan"
        case mode
        case logLevel = "log-level"
        case ipv6
        case tcpConcurrent = "tcp-concurrent"
        case findProcessMode = "find-process-mode"
        case port
        case socksPort = "socks-port"
        case redirPort = "redir-port"
        case tproxyPort = "tproxy-port"
        case mixedPort = "mixed-port"
        case tun
        case externalController = "external-controller"
        case externalUIURL = "external-ui-url"
        case externalUIName = "external-ui-name"
    }
}
