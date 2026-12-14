import Foundation

/// The OpenRouter key and model choice. The web app owns these (they're edited
/// in its AI Engine panel) and posts them over the bridge on every change, so
/// native capture uses exactly what the app uses. Kept in the app's own
/// defaults, never in the shared group the widget can read.
struct AIConfig {
    var apiKey: String
    var visionModel: String
    var textModel: String
    var useVisionForAll: Bool

    private static let key = "openrouter_config_v1"

    static func load() -> AIConfig {
        let d = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        return AIConfig(
            apiKey: d["apiKey"] as? String ?? "",
            visionModel: d["visionModel"] as? String ?? "google/gemini-2.5-flash",
            textModel: d["textModel"] as? String ?? "google/gemini-2.5-flash",
            useVisionForAll: d["useVisionForAll"] as? Bool ?? true
        )
    }

    static func save(from body: [String: Any]) {
        var d: [String: Any] = [:]
        d["apiKey"] = body["apiKey"] as? String ?? ""
        d["visionModel"] = body["visionModel"] as? String ?? ""
        d["textModel"] = body["textModel"] as? String ?? ""
        d["useVisionForAll"] = (body["useVisionForAll"] as? NSNumber)?.boolValue ?? true
        UserDefaults.standard.set(d, forKey: key)
    }

    func model(hasImage: Bool) -> String {
        hasImage || useVisionForAll ? visionModel : textModel
    }
}

struct AnalyzerError: LocalizedError {
    let message: String
    var status: Int = 0
    var raw: String = ""
    var errorDescription: String? { message }
}

/// Native port of `analyzeFood` in src/lib/ai.ts. Keep the schema and prompt in
/// step with that file so a meal logged from the widget matches one logged in
/// the app.
enum FoodAnalyzer {
    static func analyze(description: String, imageJPEG: Data?) async throws -> [String: Any] {
        let config = AIConfig.load()
        guard !config.apiKey.isEmpty else {
            throw AnalyzerError(message: "No OpenRouter key yet. Open Nutrition once and add it in AI Engine.")
        }
        let model = config.model(hasImage: imageJPEG != nil)
        guard !model.isEmpty else { throw AnalyzerError(message: "No model selected. Pick one in AI Engine.") }

        var parts: [[String: Any]] = [
            ["type": "text", "text": "Analyze this food and provide nutritional data: \(description)"],
        ]
        if let imageJPEG {
            parts.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(imageJPEG.base64EncodedString())"]])
        }
        let messages: [[String: Any]] = [
            [
                "role": "system",
                "content": "You are a precise nutrition analysis engine. Estimate the nutrition of the portion actually shown or described. "
                    + "Give a single best estimate for every field, never a range and never null.",
            ],
            ["role": "user", "content": parts],
        ]

        let reply: String
        do {
            reply = try await request(config: config, model: model, messages: messages, responseFormat: [
                "type": "json_schema",
                "json_schema": ["name": "food_analysis", "strict": true, "schema": foodSchema],
            ])
        } catch let error as AnalyzerError {
            // Same fallback as the web app: models without structured output get
            // the schema in the prompt instead.
            let detail = (error.raw + error.message).lowercased()
            let formatProblem = error.status == 400 || detail.contains("response_format")
                || detail.contains("json_schema") || detail.contains("structured output")
            guard formatProblem else { throw error }
            let schemaText = String(data: try JSONSerialization.data(withJSONObject: foodSchema), encoding: .utf8) ?? ""
            reply = try await request(config: config, model: model, messages: messages + [[
                "role": "system",
                "content": "Reply with a single raw JSON value matching this JSON Schema. No prose, no markdown fences.\n" + schemaText,
            ]], responseFormat: nil)
        }

        guard let food = parseJSONObject(reply) else {
            throw AnalyzerError(message: "The model did not return usable JSON.")
        }
        return food
    }

    // MARK: Request

    private static func request(config: AIConfig, model: String, messages: [[String: Any]],
                                responseFormat: [String: Any]?) async throws -> String {
        var body: [String: Any] = [
            "model": model,
            "messages": messages,
            "max_tokens": 2048,
            "temperature": 0.2,
        ]
        if let responseFormat { body["response_format"] = responseFormat }

        var req = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://github.com/Antiadvocate/Nutrition", forHTTPHeaderField: "HTTP-Referer")
        req.setValue("Nutrition", forHTTPHeaderField: "X-Title")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let text = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw AnalyzerError(message: "OpenRouter returned an unreadable response: \(text)", status: status)
        }

        if !(200..<300).contains(status) || json["error"] != nil {
            let errorValue = (json["error"] as? [String: Any])?["message"] ?? json["error"] ?? "HTTP \(status)"
            let raw = (errorValue as? String) ?? String(describing: errorValue)
            throw AnalyzerError(message: friendly(status: status, message: raw, model: model), status: status, raw: raw)
        }

        let message = ((json["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any])?["content"]
        let text: String
        if let s = message as? String {
            text = s
        } else if let partsOut = message as? [[String: Any]] {
            text = partsOut.compactMap { $0["text"] as? String }.joined()
        } else {
            text = ""
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AnalyzerError(message: "\(model) returned an empty response. Try a different model.", status: status)
        }
        return text
    }

    private static func friendly(status: Int, message: String, model: String) -> String {
        switch status {
        case 401: return "OpenRouter rejected the API key. Check it in AI Engine."
        case 402: return "That model needs credits on your OpenRouter account."
        case 429: return "Rate limited by OpenRouter. It will retry."
        case 404: return "\(model) is not available on OpenRouter right now."
        default: return message
        }
    }

    // MARK: Lenient JSON

    /// Pulls the first JSON object out of a reply, tolerating fences and preamble.
    static func parseJSONObject(_ reply: String) -> [String: Any]? {
        var s = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fence = s.range(of: "```"), let end = s.range(of: "```", range: fence.upperBound..<s.endIndex) {
            var inner = String(s[fence.upperBound..<end.lowerBound])
            if inner.lowercased().hasPrefix("json") { inner = String(inner.dropFirst(4)) }
            s = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let obj = decode(s) { return obj }

        let chars = Array(s)
        guard let start = chars.firstIndex(of: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        for i in start..<chars.count {
            let ch = chars[i]
            if inString {
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                continue
            }
            if ch == "\"" { inString = true } else if ch == "{" { depth += 1 } else if ch == "}" {
                depth -= 1
                if depth == 0 { return decode(String(chars[start...i])) }
            }
        }
        return nil
    }

    private static func decode(_ s: String) -> [String: Any]? {
        guard let data = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: Schema (mirrors foodProperties(false) in src/lib/ai.ts)

    private static let foodProperties: [(String, [String: Any])] = [
        ("simpleName", ["type": "string", "description": "A short, clean name for the food (e.g., 'Chicken Breast', 'Banana')"]),
        ("emoji", ["type": "string", "description": "A single emoji that best represents this food (e.g., 🍎, 🍗, 🥗, 🍚)"]),
        ("quantity", ["type": "string", "description": "The amount (e.g., '150g', '1 medium', '2 slices')"]),
        ("baseQuantity", ["type": "number", "description": "The numeric value of the quantity (e.g., 150 for 150g). Never zero."]),
        ("unit", ["type": "string", "description": "The unit of measurement (e.g., 'g', 'medium', 'slices')"]),
        ("calories", ["type": "number", "description": "Total calories"]),
        ("protein", ["type": "number", "description": "Total protein in grams"]),
        ("carbs", ["type": "number", "description": "Total carbohydrates in grams"]),
        ("fats", ["type": "number", "description": "Total fats in grams"]),
        ("fiber", ["type": "number", "description": "Total fiber in grams"]),
        ("giIndex", ["type": "string", "description": "Glycemic Index category (Low, Medium, High, None)"]),
        ("satiety", ["type": "string", "description": "Satiety level (Low, Medium, High)"]),
        ("sodium", ["type": "number", "description": "Sodium in mg"]),
        ("potassium", ["type": "number", "description": "Potassium in mg"]),
        ("iron", ["type": "number", "description": "Iron in mg"]),
        ("calcium", ["type": "number", "description": "Calcium in mg"]),
        ("vitaminC", ["type": "number", "description": "Vitamin C in mg"]),
        ("vitaminD", ["type": "number", "description": "Vitamin D in mcg"]),
        ("processingScore", ["type": "number", "description": "NOVA classification from 1 (unprocessed) to 4 (ultra-processed)"]),
        ("processingCategory", ["type": "string", "description": "Degree of processing: e.g. 'Minimally Processed', 'Processed', 'Ultra-Processed'"]),
        ("ingredients", ["type": "array", "items": ["type": "string"], "description": "List of ingredients utilized (e.g., ['Salmon', 'Salt', 'Dill'])"]),
        ("positives", ["type": "array", "items": ["type": "string"], "description": "Upsides or benefits of the ingredients utilized"]),
        ("negatives", ["type": "array", "items": ["type": "string"], "description": "Downsides, risks or additives of the ingredients utilized"]),
    ]

    private static let foodSchema: [String: Any] = [
        "type": "object",
        "properties": Dictionary(uniqueKeysWithValues: foodProperties),
        "required": foodProperties.map { $0.0 },
        "additionalProperties": false,
    ]
}

/// Lenient reads of a model's food object, for notifications and the widget.
/// The web store does the full clean-up when it takes the meal in.
extension Dictionary where Key == String, Value == Any {
    func number(_ key: String) -> Double {
        if let n = self[key] as? NSNumber { return n.doubleValue }
        if let s = self[key] as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)) { return d }
        return 0
    }

    var foodName: String {
        (self["simpleName"] as? String) ?? (self["name"] as? String) ?? "Meal"
    }
}
