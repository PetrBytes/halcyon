import Foundation

/// USD per million tokens.
public struct ModelPrice: Equatable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    /// Prompt caching writes cost 1.25x (5-minute) or 2x (1-hour) the input price.
    public var cacheWrite5m: Double { input * 1.25 }
    public var cacheWrite1h: Double { input * 2 }

    public init(_ input: Double, _ output: Double, cacheRead: Double? = nil) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead ?? input * 0.1
    }

    public func cost(_ t: TokenCounts, fast: Bool = false) -> Double {
        let sum = Double(t.input) * input + Double(t.output) * output
            + Double(t.cacheWrite5m) * cacheWrite5m + Double(t.cacheWrite1h) * cacheWrite1h
            + Double(t.cacheRead) * cacheRead
        return sum / 1_000_000 * (fast ? 2 : 1)
    }
}

/// Anthropic API list prices, used to estimate what Claude Code usage is worth.
/// Update the table when prices change; unknown models fall back to their family's price.
public enum ClaudePricing {
    /// Most specific prefix first. Prices as of Nov 2026.
    static let table: [(prefix: String, price: ModelPrice)] = [
        ("claude-fable-5-2", ModelPrice(8, 40, cacheRead: 0.20)),
        ("claude-mythos-5-2", ModelPrice(8, 40, cacheRead: 0.20)),
        ("claude-fable-5", ModelPrice(10, 50)),
        ("claude-mythos-5", ModelPrice(10, 50)),
        ("claude-opus-5-5", ModelPrice(4, 20, cacheRead: 0.20)),
        ("claude-opus-5", ModelPrice(5, 25)),
        ("claude-opus-4-8", ModelPrice(5, 25)),
        ("claude-opus-4-7", ModelPrice(5, 25)),
        ("claude-opus-4-6", ModelPrice(5, 25)),
        ("claude-opus-4-5", ModelPrice(5, 25)),
        ("claude-opus-4", ModelPrice(15, 75)),
        ("claude-sonnet-5-5", ModelPrice(2, 10, cacheRead: 0.10)),
        ("claude-sonnet-5", ModelPrice(2, 10)),
        ("claude-sonnet-4", ModelPrice(3, 15)),
        ("claude-haiku-5-5", ModelPrice(0.10, 0.50)),
        ("claude-haiku-4", ModelPrice(1, 5)),
        ("claude-3-7-sonnet", ModelPrice(3, 15)),
        ("claude-3-5-sonnet", ModelPrice(3, 15)),
        ("claude-3-5-haiku", ModelPrice(0.80, 4)),
        ("claude-3-opus", ModelPrice(15, 75)),
        ("claude-3-haiku", ModelPrice(0.25, 1.25)),
    ]
    /// Claude Haiku 5.5 above 100K prompt tokens in one request.
    static let haiku55LongPrompt = ModelPrice(0.50, 2.50)

    /// Price for a model id such as "claude-opus-5-5" (date suffixes and platform prefixes
    /// like "us.anthropic." are fine). Nil for ids that aren't Claude models ("<synthetic>").
    public static func price(for model: String) -> ModelPrice? {
        let id = canonical(model)
        if let hit = table.first(where: { id.hasPrefix($0.prefix) }) { return hit.price }
        if id.contains("fable") || id.contains("mythos") { return ModelPrice(10, 50) }
        if id.contains("opus") { return ModelPrice(5, 25) }
        if id.contains("sonnet") { return ModelPrice(3, 15) }
        if id.contains("haiku") { return ModelPrice(1, 5) }
        return nil
    }

    /// Estimated cost of one response.
    public static func cost(model: String, tokens: TokenCounts, fast: Bool = false) -> Double {
        let id = canonical(model)
        if id.hasPrefix("claude-haiku-5-5"), tokens.prompt > 100_000 {
            return haiku55LongPrompt.cost(tokens, fast: fast)
        }
        return price(for: id)?.cost(tokens, fast: fast) ?? 0
    }

    /// "claude-opus-5-5-20260101" → "Opus 5.5", "claude-3-5-sonnet-20241022" → "Sonnet 3.5".
    public static func displayName(for model: String) -> String {
        let id = canonical(model)
        guard id.hasPrefix("claude-") else { return model.isEmpty ? "Other" : model }
        var family: String?
        var version: [String] = []
        for part in id.dropFirst("claude-".count).split(separator: "-") {
            if part.allSatisfy(\.isNumber) {
                if part.count <= 2 { version.append(String(part)) }   // skip date stamps
            } else if family == nil {
                family = part.prefix(1).uppercased() + part.dropFirst()
            }
        }
        guard let family else { return model }
        return version.isEmpty ? family : "\(family) \(version.joined(separator: "."))"
    }

    static func canonical(_ model: String) -> String {
        var lower = model.lowercased()
        if let bracket = lower.firstIndex(of: "[") { lower = String(lower[..<bracket]) }   // "…[1m]"
        if let r = lower.range(of: "claude-") { return String(lower[r.lowerBound...]) }
        return lower
    }
}
