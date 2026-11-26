import Foundation
import FoundationModels

struct CommitMessage: Sendable {
    var summary: String
    var body: String
}

enum CommitWriter {
    static var availability: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.appleIntelligenceNotEnabled): "Turn on Apple Intelligence in System Settings."
        case .unavailable(.deviceNotEligible): "Apple Intelligence is not available on this Mac. Choose another provider to write commit messages."
        case .unavailable(.modelNotReady): "Apple Intelligence is getting ready. Try again when the model has finished downloading."
        case .unavailable: "Apple Intelligence is currently unavailable."
        }
    }

    static func generate(diff: String, provider: AIProvider, model: String, instruction: String) async throws -> CommitMessage {
        let system = CommitPrompt.system + "\n\nThe user's style preferences: \(instruction)"
        let limit = provider == .apple ? 6_000 : 30_000
        let prompt = CommitPrompt.user(diff: diff, limit: limit)
        var message = try await respond(provider: provider, model: model, system: system, prompt: prompt)
        // Small models sometimes answer with generic or borrowed wording; ask once more, pointing back at the diff.
        if !CommitPrompt.isGrounded(summary: message.summary, in: diff) {
            let retry = prompt + "\n\nYour previous summary, \"\(message.summary)\", did not describe this diff. Name the specific screens, types or behaviour that changed."
            if let second = try? await respond(provider: provider, model: model, system: system, prompt: retry) { message = second }
        }
        return message
    }

    private static func respond(provider: AIProvider, model: String, system: String, prompt: String) async throws -> CommitMessage {
        let text: String
        if provider == .apple {
            if let reason = availability { throw GitFailure(reason) }
            let session = LanguageModelSession(instructions: system)
            text = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.3)).content
        } else {
            let key = KeychainStore.read(provider)
            guard !key.isEmpty else { throw GitFailure("Add your \(provider.name) key in Settings → Intelligence.") }
            guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw GitFailure("Choose a model in Settings → Intelligence.") }
            text = try await request(provider: provider, model: model, key: key, system: system, prompt: prompt)
        }
        let lines = text.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
        let summary = CommitPrompt.clean(summary: lines.first ?? "")
        guard !summary.isEmpty else { throw GitFailure("The model returned an empty message. Please try again.") }
        return CommitMessage(summary: summary, body: lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func request(provider: AIProvider, model: String, key: String, system: String, prompt: String) async throws -> String {
        let endpoint: String
        switch provider {
        case .claude: endpoint = "https://api.anthropic.com/v1/messages"
        case .openAI: endpoint = "https://api.openai.com/v1/chat/completions"
        case .openRouter: endpoint = "https://openrouter.ai/api/v1/chat/completions"
        case .apple: throw GitFailure("Choose a remote provider.")
        }
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = ["model": model]
        if provider == .claude {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            payload["max_tokens"] = 1_024
            payload["system"] = system
            payload["messages"] = [["role": "user", "content": prompt]]
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            payload["messages"] = [["role": "system", "content": system], ["role": "user", "content": prompt]]
            if provider == .openRouter { request.setValue("Silver", forHTTPHeaderField: "X-Title") }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GitFailure("The provider returned an invalid response.") }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(http.statusCode) else {
            let detail = (json?["error"] as? [String: Any])?["message"] as? String
            throw GitFailure(detail ?? "\(provider.name) returned HTTP \(http.statusCode).")
        }
        if provider == .claude, let content = json?["content"] as? [[String: Any]] {
            return content.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        if let choices = json?["choices"] as? [[String: Any]], let message = choices.first?["message"] as? [String: Any], let text = message["content"] as? String { return text }
        throw GitFailure("\(provider.name) returned no commit message.")
    }
}
