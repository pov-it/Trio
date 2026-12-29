import Foundation

// MARK: - AI Service Adapter

/// Provider-agnostic HTTP client for AI API calls.
/// Supports Google Gemini, OpenAI, Anthropic, and custom OpenAI-compatible endpoints.
extension AIInsights {
    enum AIServiceAdapter {
        // MARK: - Request/Response Types

        struct AIRequest {
            let model: String
            let messages: [ChatMessagePayload]
            let temperature: Double?
            let topP: Double?
            let topK: Int?
            let maxTokens: Int?
            /// Single primary image (kept for backward compatibility with
            /// existing call sites). When sending multiple images, populate
            /// `additionalImageData` with the rest — the provider serializers
            /// will attach `imageData` first, followed by all of
            /// `additionalImageData`, to the final user message.
            var imageData: Data? = nil
            var additionalImageData: [Data] = []
            /// Short meal video, including its audio track, sent as one inline Gemini part.
            var videoData: Data? = nil
            var videoMimeType: String = "video/mp4"
            var responseFormat: [String: Any]? = nil
            /// When true, minimize Gemini thinking using the model generation's supported API.
            /// Thinking models otherwise spend the output-token budget on hidden
            /// reasoning — slower and prone to truncating the JSON answer. Only
            /// affects Gemini; ignored by other providers.
            var disableThinking: Bool = false
            /// FoodFinder requests use about 20 seconds, then one retry.
            var timeout: TimeInterval? = nil

            /// All images this request carries, in order — convenience for the
            /// provider serializers.
            var allImages: [Data] {
                var out: [Data] = []
                if let imageData { out.append(imageData) }
                out.append(contentsOf: additionalImageData)
                return out
            }
        }

        struct ChatMessagePayload {
            let role: Role
            let content: String
            /// Populated on an `assistant` turn that requested one or more tools.
            var toolCalls: [ToolCall]? = nil
            /// On a `.tool` result turn: which tool call this message answers.
            var toolCallID: String? = nil
            /// On a `.tool` result turn: the tool/function name (Gemini needs it).
            var toolName: String? = nil

            enum Role: String {
                case system
                case user
                case assistant
                case tool
            }
        }

        /// A tool the model may call. `parameters` is a JSON-Schema object.
        struct ToolSpec {
            let name: String
            let description: String
            let parameters: [String: Any]
        }

        /// A tool invocation requested by the model. Arguments are kept as a raw
        /// JSON string so the value is trivially Sendable and parsed on demand.
        struct ToolCall: Sendable {
            let id: String
            let name: String
            let argumentsJSON: String
            /// Gemini thinking models attach a signature to each functionCall
            /// part; it MUST be echoed back when the call is replayed in the
            /// conversation history or Gemini rejects the request (HTTP 400).
            var thoughtSignature: String? = nil
        }

        struct AIResponse {
            let text: String
            let model: String?
            let usage: Usage?
            /// Non-empty when the model asked to call one or more tools instead
            /// of (or in addition to) emitting final text.
            var toolCalls: [ToolCall] = []
            /// Pages cited by Google Search grounding or URL context.
            var groundingCitations: [FoodFinderGrounding.Citation] = []

            struct Usage {
                let promptTokens: Int?
                let completionTokens: Int?
                let totalTokens: Int?
            }
        }

        enum AIError: LocalizedError {
            case invalidURL
            case noAPIKey
            case httpError(statusCode: Int, body: String)
            case parsingError(String)
            case noContent
            case rateLimited(retryAfter: Double?)
            case networkError(Error)

            var errorDescription: String? {
                switch self {
                case .invalidURL:
                    return String(localized: "Invalid API URL", comment: "AI error message")
                case .noAPIKey:
                    return String(localized: "API key is missing", comment: "AI error message")
                case let .httpError(statusCode, body):
                    return String(localized: "API error (\(statusCode)): \(body)", comment: "AI error with status code")
                case let .parsingError(detail):
                    return String(localized: "Could not parse response: \(detail)", comment: "AI error message")
                case .noContent:
                    return String(localized: "No content in response", comment: "AI error message")
                case let .rateLimited(retryAfter):
                    if let retryAfter {
                        return String(localized: "Rate limited. Try again in \(Int(retryAfter))s.", comment: "AI rate limit error")
                    }
                    return String(localized: "Rate limited. Please try again later.", comment: "AI rate limit error")
                case let .networkError(error):
                    return String(localized: "Network error: \(error.localizedDescription)", comment: "AI network error")
                }
            }
        }

        // MARK: - Main Send Method

        static func send(
            request: AIRequest,
            provider: AIProvider,
            baseURL: String,
            apiKey: String
        ) async throws -> AIResponse {
            guard !apiKey.isEmpty else { throw AIError.noAPIKey }

            switch provider {
            case .google:
                return try await sendGemini(request: request, baseURL: baseURL, apiKey: apiKey)
            case .openai, .tilly, .custom:
                return try await sendOpenAICompatible(request: request, baseURL: baseURL, apiKey: apiKey)
            case .anthropic:
                return try await sendAnthropic(request: request, baseURL: baseURL, apiKey: apiKey)
            }
        }

        /// Tool-enabled variant used by the FoodFinder agentic loop. The model
        /// may respond with `toolCalls`; the caller executes them and sends the
        /// growing conversation back until the model returns final text.
        static func send(
            request: AIRequest,
            provider: AIProvider,
            baseURL: String,
            apiKey: String,
            tools: [ToolSpec],
            geminiGrounding: Bool,
            urlContext: Bool = false,
            includeServerSideToolInvocations: Bool = false
        ) async throws -> AIResponse {
            guard !apiKey.isEmpty else { throw AIError.noAPIKey }

            switch provider {
            case .google:
                return try await sendGemini(
                    request: request, baseURL: baseURL, apiKey: apiKey,
                    tools: tools,
                    grounding: geminiGrounding,
                    urlContext: urlContext,
                    includeServerSideToolInvocations: includeServerSideToolInvocations
                )
            case .openai, .tilly, .custom:
                return try await sendOpenAICompatible(
                    request: request, baseURL: baseURL, apiKey: apiKey, tools: tools
                )
            case .anthropic:
                return try await sendAnthropic(
                    request: request, baseURL: baseURL, apiKey: apiKey, tools: tools
                )
            }
        }

        // MARK: - JSON helpers (tool arguments / results)

        private static func jsonString(from object: Any) -> String {
            guard JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object),
                  let string = String(data: data, encoding: .utf8)
            else { return "{}" }
            return string
        }

        private static func jsonObject(from string: String) -> [String: Any] {
            guard let data = string.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return [:] }
            return object
        }

        private static func addTemperaturePreferredSampling(
            from request: AIRequest,
            to body: inout [String: Any],
            topPKey: String
        ) {
            if let temp = request.temperature {
                body["temperature"] = temp
            } else if let topP = request.topP {
                body[topPKey] = topP
            }
        }

        private static func addAnthropicSampling(
            from request: AIRequest,
            to body: inout [String: Any]
        ) {
            if let temp = request.temperature {
                body["temperature"] = temp
                return
            }

            if let topP = request.topP { body["top_p"] = topP }
            if let topK = request.topK { body["top_k"] = topK }
        }

        // MARK: - Test Connection

        static func testConnection(
            provider: AIProvider,
            model: String,
            baseURL: String,
            apiKey: String
        ) async throws -> Bool {
            let testRequest = AIRequest(
                model: model,
                messages: [
                    ChatMessagePayload(role: .user, content: "Say 'OK' if you can read this.")
                ],
                temperature: 0,
                topP: nil,
                topK: nil,
                maxTokens: 10
            )
            _ = try await send(request: testRequest, provider: provider, baseURL: baseURL, apiKey: apiKey)
            return true
        }

        // MARK: - Audio Transcription

        static func transcribeAudio(
            audioData: Data,
            mimeType: String,
            provider: AIProvider,
            model: String,
            baseURL: String,
            apiKey: String,
            languageHint: String
        ) async throws -> String {
            guard !apiKey.isEmpty else { throw AIError.noAPIKey }

            switch provider {
            case .google:
                return try await transcribeGeminiAudio(
                    audioData: audioData,
                    mimeType: mimeType,
                    model: model,
                    baseURL: baseURL,
                    apiKey: apiKey,
                    languageHint: languageHint
                )
            case .openai, .custom:
                return try await transcribeOpenAICompatibleAudio(
                    audioData: audioData,
                    mimeType: mimeType,
                    model: model,
                    baseURL: baseURL,
                    apiKey: apiKey,
                    languageHint: languageHint
                )
            case .anthropic, .tilly:
                throw AIError.parsingError("The selected provider does not support audio transcription in this FoodFinder flow.")
            }
        }

        private static func transcribeGeminiAudio(
            audioData: Data,
            mimeType: String,
            model: String,
            baseURL: String,
            apiKey: String,
            languageHint: String
        ) async throws -> String {
            let urlString: String
            if baseURL.contains(":generateContent") || baseURL.contains(":streamGenerateContent") {
                urlString = "\(baseURL)?key=\(apiKey)"
            } else {
                let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                urlString = "\(trimmed)/\(model):generateContent?key=\(apiKey)"
            }

            guard let url = URL(string: urlString) else { throw AIError.invalidURL }

            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "POST"
            urlRequest.addValue("application/json", forHTTPHeaderField: "Content-Type")

            let prompt = """
            Transcribe this short spoken FoodFinder meal description.
            Language hint: \(languageHint).
            Return only the transcript. Do not translate, summarize, add punctuation notes, or wrap it in JSON.
            """
            var generationConfig: [String: Any] = ["maxOutputTokens": 512]
            if !usesModernGeminiParameters(model: model, baseURL: baseURL) {
                generationConfig["temperature"] = 0
            }
            let body: [String: Any] = [
                "contents": [[
                    "role": "user",
                    "parts": [
                        [
                            "inline_data": [
                                "mime_type": mimeType,
                                "data": audioData.base64EncodedString()
                            ]
                        ],
                        ["text": prompt]
                    ]
                ]],
                "generationConfig": generationConfig
            ]
            urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await performRequest(urlRequest)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw AIError.parsingError("Invalid response type")
            }
            guard httpResponse.statusCode == 200 else {
                let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
                throw AIError.httpError(statusCode: httpResponse.statusCode, body: errorBody)
            }

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let firstCandidate = candidates.first,
                  let content = firstCandidate["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]]
            else {
                throw AIError.parsingError("Could not parse Gemini transcription response")
            }

            let transcript = parts
                .compactMap { $0["text"] as? String }
                .joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !transcript.isEmpty else { throw AIError.noContent }
            return transcript
        }

        private static func transcribeOpenAICompatibleAudio(
            audioData: Data,
            mimeType: String,
            model: String,
            baseURL: String,
            apiKey: String,
            languageHint: String
        ) async throws -> String {
            guard let url = openAITranscriptionURL(from: baseURL) else { throw AIError.invalidURL }

            let boundary = "Boundary-\(UUID().uuidString)"
            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "POST"
            urlRequest.addValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            urlRequest.addValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = multipartBody(
                boundary: boundary,
                fields: [
                    "model": model,
                    "response_format": "json",
                    "prompt": "Transcribe this FoodFinder meal description in the same language the user spoke. Language hint: \(languageHint)."
                ],
                fileField: "file",
                fileName: "foodfinder-dictation.m4a",
                mimeType: mimeType,
                fileData: audioData
            )

            let (data, response) = try await performRequest(urlRequest)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw AIError.parsingError("Invalid response type")
            }
            guard httpResponse.statusCode == 200 else {
                let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
                throw AIError.httpError(statusCode: httpResponse.statusCode, body: errorBody)
            }

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let text = json["text"] as? String
            {
                let transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !transcript.isEmpty else { throw AIError.noContent }
                return transcript
            }

            if let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !text.isEmpty
            {
                return text
            }

            throw AIError.parsingError("Could not parse transcription response")
        }

        // MARK: - Google Gemini

        private static func sendGemini(
            request: AIRequest,
            baseURL: String,
            apiKey: String,
            tools: [ToolSpec] = [],
            grounding: Bool = false,
            urlContext: Bool = false,
            includeServerSideToolInvocations: Bool = false
        ) async throws -> AIResponse {
            // Build the URL: baseURL should end with the model-specific endpoint
            // e.g. https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent
            let urlString: String
            if baseURL.contains(":generateContent") || baseURL.contains(":streamGenerateContent") {
                urlString = "\(baseURL)?key=\(apiKey)"
            } else {
                // Construct from base: baseURL/model:generateContent
                let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                urlString = "\(trimmed)/\(request.model):generateContent?key=\(apiKey)"
            }

            guard let url = URL(string: urlString) else { throw AIError.invalidURL }

            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "POST"
            urlRequest.timeoutInterval = request.timeout ?? 60
            urlRequest.addValue("application/json", forHTTPHeaderField: "Content-Type")

            // Build Gemini request body. Gemini uses "user"/"model" roles only;
            // the system prompt goes in systemInstruction. Tool results are sent
            // as a "user" content carrying a functionResponse part.
            var contents: [[String: Any]] = []
            let userMessages = request.messages.filter { $0.role == .user }
            let lastUserIndex = userMessages.indices.last
            var userMessageCounter = -1
            for msg in request.messages {
                if msg.role == .system { continue } // handled separately

                // Tool result turn → functionResponse part under a "user" content.
                if msg.role == .tool {
                    contents.append([
                        "role": "user",
                        "parts": [[
                            "functionResponse": [
                                "id": msg.toolCallID ?? msg.toolName ?? "tool",
                                "name": msg.toolName ?? "tool",
                                "response": ["result": msg.content]
                            ]
                        ]]
                    ])
                    continue
                }

                let role = msg.role == .assistant ? "model" : "user"
                var parts: [[String: Any]] = []

                // Assistant turn that requested tools → functionCall parts.
                if msg.role == .assistant, let calls = msg.toolCalls, !calls.isEmpty {
                    for call in calls {
                        var fcPart: [String: Any] = [
                            "functionCall": [
                                "name": call.name,
                                "args": jsonObject(from: call.argumentsJSON)
                            ]
                        ]
                        // Echo the thinking-model signature back, required on replay.
                        if let signature = call.thoughtSignature {
                            fcPart["thoughtSignature"] = signature
                        }
                        parts.append(fcPart)
                    }
                    if !msg.content.isEmpty { parts.append(["text": msg.content]) }
                } else {
                    parts.append(["text": msg.content])
                }

                // Attach any images to the LAST user message so the model sees
                // them in context of the most recent prompt.
                if msg.role == .user {
                    userMessageCounter += 1
                    if userMessageCounter == lastUserIndex {
                        for img in request.allImages {
                            parts.insert([
                                "inline_data": [
                                    "mime_type": "image/jpeg",
                                    "data": img.base64EncodedString()
                                ]
                            ], at: 0)
                        }
                        if let video = request.videoData, !video.isEmpty {
                            parts.insert([
                                "inline_data": [
                                    "mime_type": request.videoMimeType,
                                    "data": video.base64EncodedString()
                                ]
                            ], at: 0)
                        }
                    }
                }

                contents.append([
                    "role": role,
                    "parts": parts
                ])
            }

            var body: [String: Any] = ["contents": contents]

            // System instruction from system messages
            let systemMessages = request.messages.filter { $0.role == .system }
            if let systemMsg = systemMessages.first {
                body["systemInstruction"] = ["parts": [["text": systemMsg.content]]]
            }

            // Tools: function declarations + optional built-in Google Search.
            var toolEntries: [[String: Any]] = []
            if !tools.isEmpty {
                toolEntries.append([
                    "functionDeclarations": tools.map { tool in
                        [
                            "name": tool.name,
                            "description": tool.description,
                            "parameters": tool.parameters
                        ] as [String: Any]
                    }
                ])
            }
            if grounding {
                toolEntries.append(["google_search": [String: Any]()])
            }
            if urlContext {
                toolEntries.append(["url_context": [String: Any]()])
            }
            if !toolEntries.isEmpty {
                body["tools"] = toolEntries
            }
            // Gemini 3 can combine Google Search / URL context with function declarations
            // when this flag is set. Older comments that said the combination returns HTTP 400
            // apply to models before that flag existed.
            if includeServerSideToolInvocations || (grounding && !tools.isEmpty) || (urlContext && !tools.isEmpty) {
                body["toolConfig"] = ["includeServerSideToolInvocations": true]
            }

            // Generation config. Note: Gemini rejects responseMimeType=json when
            // function declarations are present, so skip it whenever tools are set.
            var genConfig: [String: Any] = [:]
            let usesModernParameters = usesModernGeminiParameters(model: request.model, baseURL: baseURL)
            if !usesModernParameters {
                if let temp = request.temperature { genConfig["temperature"] = temp }
                if let topP = request.topP { genConfig["topP"] = topP }
                if let topK = request.topK { genConfig["topK"] = topK }
            }
            if let maxTokens = request.maxTokens { genConfig["maxOutputTokens"] = maxTokens }
            if request.responseFormat != nil, toolEntries.isEmpty {
                genConfig["responseMimeType"] = "application/json"
            }
            if request.disableThinking,
               let thinking = geminiThinkingConfigWhenDisabling(model: request.model, baseURL: baseURL)
            {
                genConfig["thinkingConfig"] = thinking
            }
            if !genConfig.isEmpty {
                body["generationConfig"] = genConfig
            }

            urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await performRequest(urlRequest)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw AIError.parsingError("Invalid response type")
            }

            if httpResponse.statusCode == 429 {
                let retryAfter = httpResponse.value(forHTTPHeaderField: "retry-after").flatMap(Double.init)
                throw AIError.rateLimited(retryAfter: retryAfter)
            }

            guard httpResponse.statusCode == 200 else {
                let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
                throw AIError.httpError(statusCode: httpResponse.statusCode, body: errorBody)
            }

            // Parse Gemini response. Parts may contain text and/or functionCall.
            let rawBody = String(data: data, encoding: .utf8) ?? "<non-utf8 body>"
            let bodyPreview = rawBody.count > 500 ? String(rawBody.prefix(500)) + "…" : rawBody
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AIError.parsingError("Gemini returned a non-JSON 200 response: \(bodyPreview)")
            }
            // Gemini can return 200 with no candidates when the prompt is blocked
            // (safety / recitation) or the model name is not a valid generateContent
            // model — surface the real reason instead of a generic parse failure.
            guard let candidates = json["candidates"] as? [[String: Any]],
                  let firstCandidate = candidates.first,
                  let content = firstCandidate["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]]
            else {
                if let promptFeedback = json["promptFeedback"] as? [String: Any],
                   let blockReason = promptFeedback["blockReason"] as? String {
                    throw AIError.parsingError("Gemini blocked the request (\(blockReason)). Body: \(bodyPreview)")
                }
                throw AIError.parsingError("Gemini response had no usable candidates. Check the model name is valid. Body: \(bodyPreview)")
            }

            let text = parts.compactMap { $0["text"] as? String }.joined()
            var toolCalls: [ToolCall] = []
            for (idx, part) in parts.enumerated() {
                guard let fc = part["functionCall"] as? [String: Any],
                      let name = fc["name"] as? String else { continue }
                let args = fc["args"] as? [String: Any] ?? [:]
                let identifier = fc["id"] as? String ?? "\(name)-\(idx)"
                toolCalls.append(ToolCall(
                    id: identifier,
                    name: name,
                    argumentsJSON: jsonString(from: args),
                    thoughtSignature: part["thoughtSignature"] as? String
                ))
            }

            let citations = FoodFinderGrounding.citations(from: json)
            guard !text.isEmpty || !toolCalls.isEmpty || !citations.isEmpty else {
                let finishReason = (candidates.first?["finishReason"] as? String) ?? "unknown"
                throw AIError.parsingError("Gemini returned an empty candidate (finishReason: \(finishReason)). Body: \(bodyPreview)")
            }

            var usage: AIResponse.Usage?
            if let usageMetadata = json["usageMetadata"] as? [String: Any] {
                usage = AIResponse.Usage(
                    promptTokens: usageMetadata["promptTokenCount"] as? Int,
                    completionTokens: usageMetadata["candidatesTokenCount"] as? Int,
                    totalTokens: usageMetadata["totalTokenCount"] as? Int
                )
            }

            return AIResponse(
                text: text,
                model: json["modelVersion"] as? String,
                usage: usage,
                toolCalls: toolCalls,
                groundingCitations: citations
            )
        }

        private static func usesModernGeminiParameters(model: String, baseURL: String) -> Bool {
            let identifier = "\(model) \(baseURL)".lowercased()
            return identifier.contains("gemini-flash-latest")
                || identifier.contains("gemini-4")
                || identifier.contains("gemini-3.8")
                || identifier.contains("gemini-3.6-")
                || identifier.contains("gemini-3.5-flash-lite")
        }

        /// Payload to turn thinking down. `gemini-flash-latest` rejects
        /// `thinkingLevel: MINIMAL` (400 INVALID_ARGUMENT); omit thinkingConfig
        /// for that SKU. `gemini-3.8-flash` rejects MINIMAL and defaults to MEDIUM,
        /// so the lowest accepted level is LOW. Earlier Gemini 3 models still accept MINIMAL.
        static func geminiThinkingConfigWhenDisabling(model: String, baseURL: String = "") -> [String: Any]? {
            let identifier = "\(model) \(baseURL)".lowercased()
            if identifier.contains("gemini-flash-latest") {
                return nil
            }
            if identifier.contains("gemini-4") || identifier.contains("gemini-3.8") {
                return ["thinkingLevel": "LOW"]
            }
            if identifier.contains("gemini-3.") {
                return ["thinkingLevel": "minimal"]
            }
            if identifier.contains("gemini-2.5") || identifier.contains("gemini-2.0") {
                return ["thinkingBudget": 0]
            }
            return nil
        }

        // MARK: - OpenAI Compatible

        private static func sendOpenAICompatible(
            request: AIRequest,
            baseURL: String,
            apiKey: String,
            tools: [ToolSpec] = []
        ) async throws -> AIResponse {
            guard let url = URL(string: baseURL) else { throw AIError.invalidURL }

            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "POST"
            urlRequest.addValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.addValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

            // OpenAI-compatible providers expect images attached to the LAST
            // user message. Find that index up front so we don't accidentally
            // attach images to earlier user turns.
            let userIndices: [Int] = request.messages.enumerated().compactMap {
                $0.element.role == .user ? $0.offset : nil
            }
            let lastUserIndex = userIndices.last
            let images = request.allImages

            var messagesPayload: [[String: Any]] = []
            for (idx, msg) in request.messages.enumerated() {
                // Tool result turn → role "tool" with tool_call_id.
                if msg.role == .tool {
                    messagesPayload.append([
                        "role": "tool",
                        "tool_call_id": msg.toolCallID ?? "",
                        "content": msg.content
                    ])
                    continue
                }

                // Assistant turn that requested tools → message with tool_calls.
                if msg.role == .assistant, let calls = msg.toolCalls, !calls.isEmpty {
                    messagesPayload.append([
                        "role": "assistant",
                        "content": msg.content,
                        "tool_calls": calls.map { call in
                            [
                                "id": call.id,
                                "type": "function",
                                "function": ["name": call.name, "arguments": call.argumentsJSON]
                            ] as [String: Any]
                        }
                    ])
                    continue
                }

                if msg.role == .user, idx == lastUserIndex, !images.isEmpty {
                    // Multimodal: send images + text as a content array.
                    var contentParts: [[String: Any]] = images.map { img in
                        [
                            "type": "image_url",
                            "image_url": ["url": "data:image/jpeg;base64,\(img.base64EncodedString())"]
                        ]
                    }
                    contentParts.append([
                        "type": "text",
                        "text": msg.content
                    ])
                    messagesPayload.append(["role": msg.role.rawValue, "content": contentParts] as [String: Any])
                } else {
                    messagesPayload.append(["role": msg.role.rawValue, "content": msg.content])
                }
            }

            var body: [String: Any] = [
                "model": request.model,
                "messages": messagesPayload
            ]
            addTemperaturePreferredSampling(from: request, to: &body, topPKey: "top_p")
            if let maxTokens = request.maxTokens { body["max_tokens"] = maxTokens }
            if let responseFormat = request.responseFormat { body["response_format"] = responseFormat }
            if !tools.isEmpty {
                body["tools"] = tools.map { tool in
                    [
                        "type": "function",
                        "function": [
                            "name": tool.name,
                            "description": tool.description,
                            "parameters": tool.parameters
                        ]
                    ] as [String: Any]
                }
            }

            urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await performRequest(urlRequest)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw AIError.parsingError("Invalid response type")
            }

            if httpResponse.statusCode == 429 {
                let retryAfter = httpResponse.value(forHTTPHeaderField: "retry-after").flatMap(Double.init)
                throw AIError.rateLimited(retryAfter: retryAfter)
            }

            guard httpResponse.statusCode == 200 else {
                let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
                throw AIError.httpError(statusCode: httpResponse.statusCode, body: errorBody)
            }

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let firstChoice = choices.first,
                  let message = firstChoice["message"] as? [String: Any]
            else {
                throw AIError.parsingError("Could not parse OpenAI response")
            }

            let content = message["content"] as? String ?? ""
            var toolCalls: [ToolCall] = []
            if let rawCalls = message["tool_calls"] as? [[String: Any]] {
                for call in rawCalls {
                    guard let function = call["function"] as? [String: Any],
                          let name = function["name"] as? String else { continue }
                    let id = call["id"] as? String ?? name
                    let args = function["arguments"] as? String ?? "{}"
                    toolCalls.append(ToolCall(id: id, name: name, argumentsJSON: args))
                }
            }

            guard !content.isEmpty || !toolCalls.isEmpty else {
                throw AIError.parsingError("Could not parse OpenAI response")
            }

            var usage: AIResponse.Usage?
            if let usageData = json["usage"] as? [String: Any] {
                usage = AIResponse.Usage(
                    promptTokens: usageData["prompt_tokens"] as? Int,
                    completionTokens: usageData["completion_tokens"] as? Int,
                    totalTokens: usageData["total_tokens"] as? Int
                )
            }

            return AIResponse(
                text: content,
                model: json["model"] as? String,
                usage: usage,
                toolCalls: toolCalls
            )
        }

        // MARK: - Anthropic

        private static func sendAnthropic(
            request: AIRequest,
            baseURL: String,
            apiKey: String,
            tools: [ToolSpec] = []
        ) async throws -> AIResponse {
            guard let url = URL(string: baseURL) else { throw AIError.invalidURL }

            var urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "POST"
            urlRequest.addValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.addValue(apiKey, forHTTPHeaderField: "x-api-key")
            urlRequest.addValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

            // Anthropic separates system from messages
            let systemMessages = request.messages.filter { $0.role == .system }
            let chatMessages = request.messages.filter { $0.role != .system }

            // Attach images to the LAST user message only — Anthropic counts
            // each image block toward the prompt token cost.
            let lastUserIdx = chatMessages.lastIndex(where: { $0.role == .user })
            let images = request.allImages

            var messagesPayload: [[String: Any]] = []
            for (idx, msg) in chatMessages.enumerated() {
                // Tool result turn → a "user" message carrying a tool_result block.
                if msg.role == .tool {
                    messagesPayload.append([
                        "role": "user",
                        "content": [[
                            "type": "tool_result",
                            "tool_use_id": msg.toolCallID ?? "",
                            "content": msg.content
                        ]]
                    ])
                    continue
                }

                // Assistant turn that requested tools → tool_use blocks.
                if msg.role == .assistant, let calls = msg.toolCalls, !calls.isEmpty {
                    var blocks: [[String: Any]] = []
                    if !msg.content.isEmpty {
                        blocks.append(["type": "text", "text": msg.content])
                    }
                    for call in calls {
                        blocks.append([
                            "type": "tool_use",
                            "id": call.id,
                            "name": call.name,
                            "input": jsonObject(from: call.argumentsJSON)
                        ])
                    }
                    messagesPayload.append(["role": "assistant", "content": blocks])
                    continue
                }

                if msg.role == .user, idx == lastUserIdx, !images.isEmpty {
                    var contentBlocks: [[String: Any]] = images.map { img in
                        [
                            "type": "image",
                            "source": [
                                "type": "base64",
                                "media_type": "image/jpeg",
                                "data": img.base64EncodedString()
                            ]
                        ]
                    }
                    contentBlocks.append([
                        "type": "text",
                        "text": msg.content
                    ])
                    messagesPayload.append(["role": msg.role.rawValue, "content": contentBlocks])
                } else {
                    messagesPayload.append(["role": msg.role.rawValue, "content": msg.content])
                }
            }

            var body: [String: Any] = [
                "model": request.model,
                "messages": messagesPayload,
                "max_tokens": request.maxTokens ?? 4096
            ]

            if let systemContent = systemMessages.first?.content {
                body["system"] = systemContent
            }
            if !tools.isEmpty {
                body["tools"] = tools.map { tool in
                    [
                        "name": tool.name,
                        "description": tool.description,
                        "input_schema": tool.parameters
                    ] as [String: Any]
                }
            }
            addAnthropicSampling(from: request, to: &body)

            urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await performRequest(urlRequest)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw AIError.parsingError("Invalid response type")
            }

            if httpResponse.statusCode == 429 {
                let retryAfter = httpResponse.value(forHTTPHeaderField: "retry-after").flatMap(Double.init)
                throw AIError.rateLimited(retryAfter: retryAfter)
            }

            guard httpResponse.statusCode == 200 else {
                let errorBody = String(data: data, encoding: .utf8) ?? "Unknown error"
                throw AIError.httpError(statusCode: httpResponse.statusCode, body: errorBody)
            }

            // Parse Anthropic response
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let contentArray = json["content"] as? [[String: Any]]
            else {
                throw AIError.parsingError("Could not parse Anthropic response")
            }

            let text = contentArray
                .compactMap { $0["text"] as? String }
                .joined(separator: "\n")

            var toolCalls: [ToolCall] = []
            for block in contentArray where (block["type"] as? String) == "tool_use" {
                guard let name = block["name"] as? String else { continue }
                let id = block["id"] as? String ?? name
                let input = block["input"] as? [String: Any] ?? [:]
                toolCalls.append(ToolCall(id: id, name: name, argumentsJSON: jsonString(from: input)))
            }

            guard !text.isEmpty || !toolCalls.isEmpty else {
                throw AIError.parsingError("Could not parse Anthropic response")
            }

            var usage: AIResponse.Usage?
            if let usageData = json["usage"] as? [String: Any] {
                usage = AIResponse.Usage(
                    promptTokens: usageData["input_tokens"] as? Int,
                    completionTokens: usageData["output_tokens"] as? Int,
                    totalTokens: nil
                )
            }

            return AIResponse(
                text: text,
                model: json["model"] as? String,
                usage: usage,
                toolCalls: toolCalls
            )
        }

        // MARK: - Shared Network Helper

        private static func openAITranscriptionURL(from baseURL: String) -> URL? {
            var trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if trimmed.hasSuffix("/chat/completions") {
                trimmed = String(trimmed.dropLast("/chat/completions".count)) + "/audio/transcriptions"
            } else if trimmed.hasSuffix("/responses") {
                trimmed = String(trimmed.dropLast("/responses".count)) + "/audio/transcriptions"
            } else if !trimmed.hasSuffix("/audio/transcriptions") {
                trimmed += "/audio/transcriptions"
            }
            return URL(string: trimmed)
        }

        private static func multipartBody(
            boundary: String,
            fields: [String: String],
            fileField: String,
            fileName: String,
            mimeType: String,
            fileData: Data
        ) -> Data {
            var body = Data()
            let lineBreak = "\r\n"

            for (name, value) in fields {
                body.appendString("--\(boundary)\(lineBreak)")
                body.appendString("Content-Disposition: form-data; name=\"\(name)\"\(lineBreak)\(lineBreak)")
                body.appendString("\(value)\(lineBreak)")
            }

            body.appendString("--\(boundary)\(lineBreak)")
            body.appendString("Content-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(fileName)\"\(lineBreak)")
            body.appendString("Content-Type: \(mimeType)\(lineBreak)\(lineBreak)")
            body.append(fileData)
            body.appendString(lineBreak)
            body.appendString("--\(boundary)--\(lineBreak)")
            return body
        }

        private static func performRequest(_ urlRequest: URLRequest) async throws -> (Data, URLResponse) {
            do {
                return try await URLSession.shared.data(for: urlRequest)
            } catch {
                throw AIError.networkError(error)
            }
        }
    }
}

private extension Data {
    mutating func appendString(_ string: String) {
        if let data = string.data(using: .utf8) {
            append(data)
        }
    }
}
