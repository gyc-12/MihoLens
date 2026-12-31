import Foundation

struct AIAdvisorService: Sendable {
    static let analyzeResponseLimit = 2 * 1024 * 1024
    static let modelListResponseLimit = 2 * 1024 * 1024
    static let testConnectionResponseLimit = 128 * 1024

    let transport: any AIAdvisorHTTPTransport

    init(transport: any AIAdvisorHTTPTransport = AIAdvisorURLSessionTransport()) {
        self.transport = transport
    }

    static func outputTokenBudget(nodeCount: Int) -> Int {
        let clamped = max(0, min(1000, nodeCount))
        return min(8192, max(1024, 400 + clamped * 140))
    }

    static func chatEndpointURL(settings: AIAdvisorSettings) throws -> URL {
        try settings.validateEndpoint()
        guard !settings.trimmedModel.isEmpty else { throw AIAdvisorError.missingModel }
        let base = try settings.baseURLComponents()
        var basePath = base.path
        while basePath.hasSuffix("/") { basePath.removeLast() }
        let model = Self.normalizedModel(settings.trimmedModel)
        let path: String
        switch settings.providerProtocol {
        case .openAICompatible:
            path = basePath + "/chat/completions"
        case .anthropic:
            path = basePath.hasSuffix("/v1") ? basePath + "/messages" : basePath + "/v1/messages"
        case .gemini:
            let encodedModel = model.addingPercentEncoding(withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? model
            path = basePath.hasSuffix("/v1beta")
                ? basePath + "/models/\(encodedModel):generateContent"
                : basePath + "/v1beta/models/\(encodedModel):generateContent"
        }
        var components = base
        components.path = path
        guard let url = components.url, url.host != nil else { throw AIAdvisorError.invalidBaseURL }
        return url
    }

    static func modelsEndpointURL(settings: AIAdvisorSettings) throws -> URL {
        try settings.validateEndpoint()
        let base = try settings.baseURLComponents()
        var basePath = base.path
        while basePath.hasSuffix("/") { basePath.removeLast() }
        let path: String
        switch settings.providerProtocol {
        case .openAICompatible:
            path = basePath + "/models"
        case .anthropic:
            path = basePath.hasSuffix("/v1") ? basePath + "/models" : basePath + "/v1/models"
        case .gemini:
            path = basePath.hasSuffix("/v1beta") ? basePath + "/models" : basePath + "/v1beta/models"
        }
        var components = base
        components.path = path
        guard let url = components.url, url.host != nil else { throw AIAdvisorError.invalidBaseURL }
        return url
    }

    static func makeChatRequest(
        settings: AIAdvisorSettings,
        apiKey: String,
        systemPrompt: String,
        userPrompt: String,
        jsonMode: Bool = true,
        maxOutputTokens: Int? = nil) throws -> URLRequest
    {
        try Self.validateChatCredentials(settings: settings, apiKey: apiKey)
        let key = apiKey.trimmed
        let url = try Self.chatEndpointURL(settings: settings)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let body: [String: Any]
        switch settings.providerProtocol {
        case .openAICompatible:
            if !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            var payload: [String: Any] = [
                "model": settings.trimmedModel,
                "stream": false,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userPrompt],
                ],
            ]
            if jsonMode {
                payload["response_format"] = ["type": "json_object"]
            }
            if let maxOutputTokens {
                payload["max_tokens"] = maxOutputTokens
            }
            body = payload
        case .anthropic:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = [
                "model": settings.trimmedModel,
                "max_tokens": maxOutputTokens ?? 2048,
                "system": systemPrompt,
                "messages": [
                    ["role": "user", "content": userPrompt],
                ],
            ]
        case .gemini:
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            var generationConfig: [String: Any] = [:]
            if jsonMode {
                generationConfig["responseMimeType"] = "application/json"
            }
            if let maxOutputTokens {
                generationConfig["maxOutputTokens"] = maxOutputTokens
            }
            var bodyDict: [String: Any] = [
                "system_instruction": ["parts": [["text": systemPrompt]]],
                "contents": [["role": "user", "parts": [["text": userPrompt]]]],
            ]
            if !generationConfig.isEmpty {
                bodyDict["generationConfig"] = generationConfig
            }
            body = bodyDict
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    static func makeModelsRequest(settings: AIAdvisorSettings, apiKey: String) throws -> URLRequest {
        try Self.validateEndpointCredentials(settings: settings, apiKey: apiKey)
        let key = apiKey.trimmed
        let url = try Self.modelsEndpointURL(settings: settings)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        switch settings.providerProtocol {
        case .openAICompatible:
            if !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
        case .anthropic:
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .gemini:
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        return request
    }

    /// Endpoint + credential validation used by model listing and test connection (does not require a model ID).
    static func validateEndpointCredentials(settings: AIAdvisorSettings, apiKey: String) throws {
        try settings.validateEndpoint()
        let key = apiKey.trimmed
        if settings.providerProtocol.requiresAPIKey || !settings.allowsEmptyAPIKey {
            guard !key.isEmpty else { throw AIAdvisorError.missingAPIKey }
        }
    }

    static func validateChatCredentials(settings: AIAdvisorSettings, apiKey: String) throws {
        try Self.validateEndpointCredentials(settings: settings, apiKey: apiKey)
        guard !settings.trimmedModel.isEmpty else { throw AIAdvisorError.missingModel }
    }

    static func normalizedModel(_ model: String) -> String {
        var value = model.trimmed
        while value.lowercased().hasPrefix("models/") {
            value = String(value.dropFirst("models/".count)).trimmed
        }
        return value
    }

    static func extractResponseText(protocol providerProtocol: AIAdvisorProtocol, data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIAdvisorError.invalidResponse
        }
        switch providerProtocol {
        case .openAICompatible:
            guard let choices = root["choices"] as? [[String: Any]], let first = choices.first else {
                throw AIAdvisorError.invalidResponse
            }
            let finishReason = (first["finish_reason"] as? String)?.trimmed.lowercased()
            if finishReason == "length" || finishReason == "max_tokens" {
                throw AIAdvisorError.responseTruncated
            }
            if finishReason == "content_filter" {
                throw AIAdvisorError.modelRefused
            }
            let message = first["message"] as? [String: Any] ?? [:]
            if let refusal = message["refusal"] as? String, !refusal.trimmed.isEmpty {
                throw AIAdvisorError.modelRefused
            }
            var text = ""
            if let content = message["content"] as? String {
                text = content
            } else if let parts = message["content"] as? [[String: Any]] {
                text = parts.compactMap { ($0["text"] as? String) }.joined(separator: "\n")
            } else if let content = first["text"] as? String {
                text = content
            }
            let trimmed = text.trimmed
            if !trimmed.isEmpty { return trimmed }
            if let reasoning = message["reasoning_content"] as? String, !reasoning.trimmed.isEmpty {
                throw AIAdvisorError.reasoningOnly
            }
            throw AIAdvisorError.emptyResponse
        case .anthropic:
            let stopReason = (root["stop_reason"] as? String)?.trimmed.lowercased()
            if stopReason == "max_tokens" {
                throw AIAdvisorError.responseTruncated
            }
            if stopReason == "refusal" {
                throw AIAdvisorError.modelRefused
            }
            let parts = root["content"] as? [[String: Any]] ?? []
            let text = parts.compactMap { part -> String? in
                if let type = part["type"] as? String, type != "text" { return nil }
                return part["text"] as? String
            }.joined(separator: "\n").trimmed
            guard !text.isEmpty else { throw AIAdvisorError.emptyResponse }
            return text
        case .gemini:
            if let feedback = root["promptFeedback"] as? [String: Any],
               let block = feedback["blockReason"] as? String, !block.trimmed.isEmpty
            {
                throw AIAdvisorError.modelRefused
            }
            let candidates = root["candidates"] as? [[String: Any]] ?? []
            var sawTruncated = false
            var sawRefusal = false
            var sawThought = false
            for candidate in candidates {
                let finishReason = (candidate["finishReason"] as? String)?.trimmed.lowercased()
                if finishReason == "max_tokens" {
                    sawTruncated = true
                    continue
                }
                if let finishReason, ["safety", "recitation", "blocklist", "prohibited_content", "spii"].contains(finishReason) {
                    sawRefusal = true
                    continue
                }
                guard let content = candidate["content"] as? [String: Any],
                      let parts = content["parts"] as? [[String: Any]]
                else { continue }
                var textPieces: [String] = []
                for part in parts {
                    let partText = (part["text"] as? String) ?? ""
                    if (part["thought"] as? Bool) == true {
                        if !partText.trimmed.isEmpty { sawThought = true }
                        continue
                    }
                    if !partText.isEmpty { textPieces.append(partText) }
                }
                let text = textPieces.joined().trimmed
                if !text.isEmpty { return text }
            }
            if sawTruncated { throw AIAdvisorError.responseTruncated }
            if sawRefusal { throw AIAdvisorError.modelRefused }
            if sawThought { throw AIAdvisorError.reasoningOnly }
            throw AIAdvisorError.emptyResponse
        }
    }

    static func parseModelIDs(protocol providerProtocol: AIAdvisorProtocol, data: Data) throws -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIAdvisorError.invalidResponse
        }
        var ids: [String] = []
        var seen = Set<String>()
        switch providerProtocol {
        case .openAICompatible, .anthropic:
            let entries = root["data"] as? [[String: Any]] ?? []
            for entry in entries {
                guard let id = (entry["id"] as? String)?.trimmed, !id.isEmpty else { continue }
                if seen.insert(id).inserted { ids.append(id) }
            }
        case .gemini:
            let entries = root["models"] as? [[String: Any]] ?? []
            for entry in entries {
                guard let rawName = (entry["name"] as? String)?.trimmed, !rawName.isEmpty else { continue }
                let id = Self.normalizedModel(rawName)
                if !id.isEmpty, seen.insert(id).inserted { ids.append(id) }
            }
        }
        guard !ids.isEmpty else { throw AIAdvisorError.invalidResponse }
        return ids
    }

    static func parseRetryAfter(_ raw: String?) -> TimeInterval? {
        guard let value = raw?.trimmed, !value.isEmpty else { return nil }
        if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 {
            return seconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return max(0, date.timeIntervalSinceNow)
            }
        }
        return nil
    }

    static func errorForHTTPStatus(_ status: Int, data: Data, retryAfter: String?, apiKey: String) -> AIAdvisorError {
        switch status {
        case 401: return .unauthorized
        case 403: return .forbidden
        case 407: return .proxyAuthRequired
        case 429: return .rateLimited(retryAfter: Self.parseRetryAfter(retryAfter))
        default:
            return .httpStatus(status, Self.sanitizedSnippet(data: data, apiKey: apiKey))
        }
    }

    static func isJSONModeUnsupportedResponse(data: Data) -> Bool {
        let text = String(decoding: data.prefix(4096), as: UTF8.self).lowercased()
        return ["response_format", "responsemimetype", "response_mime_type", "json_object"].contains { text.contains($0) }
    }

    private func sendBounded(
        _ request: URLRequest,
        route: AIAdvisorNetworkRoute,
        proxyEndpoint: AIAdvisorProxyEndpoint?,
        maxBytes: Int) async throws -> (Data, HTTPURLResponse)
    {
        do {
            return try await self.transport.send(
                request,
                route: route,
                proxyEndpoint: proxyEndpoint,
                maxBytes: maxBytes)
        } catch is CancellationError {
            throw AIAdvisorError.cancelled
        } catch let error as AIAdvisorError {
            throw error
        } catch {
            throw AIAdvisorError.networkUnreachable
        }
    }

    static func sanitizedSnippet(data: Data, apiKey: String) -> String {
        var text = ""
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
                text = message
            } else if let message = object["message"] as? String {
                text = message
            } else if let error = object["error"] as? String {
                text = error
            }
        }
        if text.isEmpty {
            text = String(decoding: data.prefix(512), as: UTF8.self)
        }
        let key = apiKey.trimmed
        if !key.isEmpty {
            text = text.replacingOccurrences(of: key, with: "[redacted]")
        }
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmed
        if text.count > 300 {
            text = String(text.prefix(300)) + "…"
        }
        return text
    }

    func analyze(
        payload: AIAdvisorPayload,
        settings: AIAdvisorSettings,
        apiKey: String,
        route: AIAdvisorNetworkRoute,
        proxyEndpoint: AIAdvisorProxyEndpoint?) async throws -> AIAdvisorReport
    {
        try Task.checkCancellation()
        let maxOutputTokens = Self.outputTokenBudget(nodeCount: payload.validNodeCount)
        let request = try Self.makeChatRequest(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: payload.systemPrompt,
            userPrompt: payload.userPrompt,
            jsonMode: true,
            maxOutputTokens: maxOutputTokens)
        var (data, response) = try await self.sendBounded(
            request,
            route: route,
            proxyEndpoint: proxyEndpoint,
            maxBytes: Self.analyzeResponseLimit)
        if response.statusCode == 400,
           settings.providerProtocol != .anthropic,
           Self.isJSONModeUnsupportedResponse(data: data)
        {
            // Some OpenAI-compatible relays, local Ollama models, and reasoning models reject
            // response_format / responseMimeType with HTTP 400; retry once without JSON mode.
            try Task.checkCancellation()
            let fallbackRequest = try Self.makeChatRequest(
                settings: settings,
                apiKey: apiKey,
                systemPrompt: payload.systemPrompt,
                userPrompt: payload.userPrompt,
                jsonMode: false,
                maxOutputTokens: maxOutputTokens)
            (data, response) = try await self.sendBounded(
                fallbackRequest,
                route: route,
                proxyEndpoint: proxyEndpoint,
                maxBytes: Self.analyzeResponseLimit)
        }
        guard (200...299).contains(response.statusCode) else {
            throw Self.errorForHTTPStatus(
                response.statusCode,
                data: data,
                retryAfter: response.value(forHTTPHeaderField: "Retry-After"),
                apiKey: apiKey)
        }
        let rawText: String
        do {
            rawText = try Self.extractResponseText(protocol: settings.providerProtocol, data: data)
        } catch let error as AIAdvisorError {
            throw error
        } catch {
            throw AIAdvisorError.invalidResponse
        }
        let parsed = AIAdvisorResponseParser.parse(rawText, payload: payload)
        let retainedPayload = payload.redacted ? payload.jsonText : nil
        switch parsed {
        case let .structured(summary, dataGapSuggestion, recommendedVerifyNodeNames, rankings):
            return AIAdvisorReport(
                summary: summary,
                dataGapSuggestion: dataGapSuggestion,
                recommendedVerifyNodeNames: recommendedVerifyNodeNames,
                rankings: rankings,
                scenario: payload.scenario,
                userHint: payload.userHint,
                model: settings.trimmedModel,
                providerProtocol: settings.providerProtocol,
                createdAt: Date(),
                requestPayloadJSON: retainedPayload,
                isFallback: false,
                fallbackText: nil,
                validNodeCount: payload.validNodeCount,
                failedNodeCount: payload.failedNodeCount,
                redacted: payload.redacted,
                dataFingerprint: payload.dataFingerprint,
                analysisContextFingerprint: payload.analysisContextFingerprint)
        case let .fallback(fallback):
            return AIAdvisorReport(
                summary: "",
                dataGapSuggestion: nil,
                recommendedVerifyNodeNames: [],
                rankings: [],
                scenario: payload.scenario,
                userHint: payload.userHint,
                model: settings.trimmedModel,
                providerProtocol: settings.providerProtocol,
                createdAt: Date(),
                requestPayloadJSON: retainedPayload,
                isFallback: true,
                fallbackText: fallback.resolvedText,
                validNodeCount: payload.validNodeCount,
                failedNodeCount: payload.failedNodeCount,
                redacted: payload.redacted,
                dataFingerprint: payload.dataFingerprint,
                analysisContextFingerprint: payload.analysisContextFingerprint)
        }
    }

    func testConnection(
        settings: AIAdvisorSettings,
        apiKey: String,
        route: AIAdvisorNetworkRoute,
        proxyEndpoint: AIAdvisorProxyEndpoint?) async throws -> AIAdvisorConnectionTestResult
    {
        try Task.checkCancellation()
        let request = try Self.makeChatRequest(
            settings: settings,
            apiKey: apiKey,
            systemPrompt: "You are a connectivity check. Reply with OK only.",
            userPrompt: "Reply with OK.",
            jsonMode: false,
            maxOutputTokens: 128)
        let clock = ContinuousClock()
        let start = clock.now
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await self.transport.send(
                request,
                route: route,
                proxyEndpoint: proxyEndpoint,
                maxBytes: Self.testConnectionResponseLimit)
        } catch let error as AIAdvisorError {
            throw error
        } catch is CancellationError {
            throw AIAdvisorError.cancelled
        } catch {
            throw AIAdvisorError.networkUnreachable
        }
        let elapsed = start.duration(to: clock.now)
        let elapsedMs = Int(elapsed.components.seconds) * 1000
            + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
        guard (200...299).contains(response.statusCode) else {
            throw Self.errorForHTTPStatus(
                response.statusCode,
                data: data,
                retryAfter: response.value(forHTTPHeaderField: "Retry-After"),
                apiKey: apiKey)
        }
        let reply: String
        do {
            reply = try Self.extractResponseText(protocol: settings.providerProtocol, data: data)
        } catch let error as AIAdvisorError {
            if error == .reasoningOnly { reply = "OK" } else { throw error }
        } catch {
            throw AIAdvisorError.invalidResponse
        }
        let preview = reply.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return AIAdvisorConnectionTestResult(
            model: settings.trimmedModel,
            elapsedMs: max(0, elapsedMs),
            replyPreview: String(preview.prefix(120)))
    }

    func fetchModels(
        settings: AIAdvisorSettings,
        apiKey: String,
        route: AIAdvisorNetworkRoute,
        proxyEndpoint: AIAdvisorProxyEndpoint?) async throws -> [String]
    {
        try Task.checkCancellation()
        let request = try Self.makeModelsRequest(settings: settings, apiKey: apiKey)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await self.transport.send(
                request,
                route: route,
                proxyEndpoint: proxyEndpoint,
                maxBytes: Self.modelListResponseLimit)
        } catch let error as AIAdvisorError {
            throw error
        } catch is CancellationError {
            throw AIAdvisorError.cancelled
        } catch {
            throw AIAdvisorError.networkUnreachable
        }
        guard (200...299).contains(response.statusCode) else {
            if [404, 405, 501].contains(response.statusCode) {
                throw AIAdvisorError.modelListUnsupported
            }
            throw Self.errorForHTTPStatus(
                response.statusCode,
                data: data,
                retryAfter: response.value(forHTTPHeaderField: "Retry-After"),
                apiKey: apiKey)
        }
        return try Self.parseModelIDs(protocol: settings.providerProtocol, data: data)
    }
}

extension NodeIPQualityFailure {
    var stableToken: String {
        switch self {
        case .rateLimited: "rate_limited"
        case .blocked: "blocked"
        case .challenge: "challenge"
        case .timeout: "timeout"
        case .unreachable: "unreachable"
        case .proxyUnavailable: "proxy_unavailable"
        case .proxyAuthRequired: "proxy_auth_required"
        case .invalidResponse: "invalid_response"
        case .routeSelectionMismatch: "route_selection_mismatch"
        }
    }
}
