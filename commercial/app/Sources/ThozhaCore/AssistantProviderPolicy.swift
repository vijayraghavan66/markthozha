import Foundation

/// Separates the general assistant's Gemini reasoning from the user's selected
/// specialist/coding engine. Fallback is used only when explicitly enabled.
public enum AssistantProviderPolicy {
    public static func general(gemini: ReasoningProvider?, fallback: ReasoningProvider? = nil,
                               allowFallback: Bool = false) -> ReasoningProvider {
        guard let gemini else { return UnconfiguredProvider(reason: "Gemini API key for assistant reasoning") }
        guard allowFallback, let fallback else { return gemini }
        return FallbackProvider(primary: gemini, secondary: fallback)
    }

    public static func coding(selected: ReasoningProvider?) -> ReasoningProvider {
        selected ?? UnconfiguredProvider(reason: "coding engine")
    }
}
