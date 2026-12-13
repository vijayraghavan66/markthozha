import Foundation

/// Small, non-evaluating arithmetic recognizer used only as an independent
/// postcondition. The UI planner still performs the task in the named app.
public struct ArithmeticObjective: Equatable, Sendable {
    public enum Operation: String, Sendable { case add, subtract, multiply, divide }
    public let left: Double
    public let right: Double
    public let operation: Operation
    public let expected: Double

    public var expectedText: String { String(format: "%.12g", expected) }
    public var expectedFact: String { "value:\(expectedText)" }

    public func expressionVisible(in observation: Observation) -> Bool {
        let lhs = NSRegularExpression.escapedPattern(for: String(format: "%.12g", left))
        let rhs = NSRegularExpression.escapedPattern(for: String(format: "%.12g", right))
        let symbol: String
        switch operation {
        case .add: symbol = #"(?:\+|plus)"#
        case .subtract: symbol = #"(?:-|−|minus)"#
        case .multiply: symbol = #"(?:×|\*|x|times?)"#
        case .divide: symbol = #"(?:÷|/|divided by)"#
        }
        let pattern = #"(?<![\d.])"# + lhs + #"\s*"# + symbol + #"\s*"# + rhs + #"(?![\d.])"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return false }
        return observation.elements.contains { element in
            [element.label, element.value ?? ""].contains { text in
                regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            }
        }
    }

    private init(left: Double, right: Double, operation: Operation) {
        self.left = left; self.right = right; self.operation = operation
        switch operation {
        case .add: expected = left + right
        case .subtract: expected = left - right
        case .multiply: expected = left * right
        case .divide: expected = left / right
        }
    }

    public static func parse(_ raw: String) -> ArithmeticObjective? {
        let number = #"(-?\d+(?:\.\d+)?)"#
        let infix: [(String, Operation)] = [
            (#"times?|multiplied\s+by|multiply\s+by|into|×|\*|\bx\b"#, .multiply),
            (#"plus|\+"#, .add), (#"minus|−|-"#, .subtract),
            (#"divided\s+by|divide\s+by|over|÷|/"#, .divide),
        ]
        for (symbol, operation) in infix {
            if let pair = capture(raw, pattern: number + #"\s*(?:"# + symbol + #")\s*"# + number),
               let result = make(pair.0, pair.1, operation) { return result }
        }

        let spoken: [(String, Operation, Bool)] = [
            (#"\b(?:multiply|multiply\s+by)\s+"# + number + #"\s+by\s+"# + number, .multiply, false),
            (#"\badd\s+"# + number + #"\s+and\s+"# + number, .add, false),
            (#"\bsubtract\s+"# + number + #"\s+from\s+"# + number, .subtract, true),
            (#"\bdivide\s+"# + number + #"\s+by\s+"# + number, .divide, false),
        ]
        for (pattern, operation, reverse) in spoken {
            if let pair = capture(raw, pattern: pattern) {
                let operands = reverse ? (pair.1, pair.0) : pair
                if let result = make(operands.0, operands.1, operation) { return result }
            }
        }
        return nil
    }

    public func resultVisible(in observation: Observation) -> Bool {
        observation.elements.contains { element in
            [element.label, element.value ?? ""].contains { raw in
                let text = raw.replacingOccurrences(of: ",", with: "")
                    .replacingOccurrences(of: "\u{200E}", with: "")
                    .replacingOccurrences(of: "\u{200F}", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.range(of: #"^-?\d+(?:\.\d+)?$"#, options: .regularExpression) != nil,
                      let displayed = Double(text), displayed.isFinite else { return false }
                return abs(displayed - expected) <= max(1e-8, abs(expected) * 1e-9)
            }
        }
    }

    private static func make(_ a: String, _ b: String, _ operation: Operation) -> ArithmeticObjective? {
        guard let left = Double(a), let right = Double(b), left.isFinite, right.isFinite,
              abs(left) <= 1_000_000_000, abs(right) <= 1_000_000_000,
              operation != .divide || right != 0 else { return nil }
        let result = ArithmeticObjective(left: left, right: right, operation: operation)
        return result.expected.isFinite && abs(result.expected) <= 1_000_000_000_000 ? result : nil
    }

    private static func capture(_ text: String, pattern: String) -> (String, String)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 3,
              let a = Range(match.range(at: 1), in: text), let b = Range(match.range(at: 2), in: text) else { return nil }
        return (String(text[a]), String(text[b]))
    }
}

/// Deterministic plan builder for a recognized arithmetic objective when the
/// chosen app exposes a standard accessible keypad. ObjectiveEngine still owns
/// dispatch, cancellation, observation and numeric postcondition verification.
public struct ArithmeticAppPlanner: ObjectivePlanner {
    public let arithmetic: ArithmeticObjective
    public init(arithmetic: ArithmeticObjective) { self.arithmetic = arithmetic }

    public func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        let buttons = observation.elements.filter { $0.role == "button" && $0.enabled }
        func label(_ variants: [String]) -> String? {
            buttons.first { button in variants.contains { button.label.caseInsensitiveCompare($0) == .orderedSame } }?.label
        }
        func fail(_ reason: String) -> Plan {
            Plan(steps: [PlanStep(action: "fail", target: "")], reason: reason)
        }
        func enter(_ value: Double) -> [PlanStep]? {
            let raw = String(format: "%.12g", abs(value))
            guard !raw.lowercased().contains("e") else { return nil }
            var result: [PlanStep] = []
            for character in raw {
                let variants: [String]
                switch character {
                case "0": variants = ["0", "Zero"]
                case "1": variants = ["1", "One"]
                case "2": variants = ["2", "Two"]
                case "3": variants = ["3", "Three"]
                case "4": variants = ["4", "Four"]
                case "5": variants = ["5", "Five"]
                case "6": variants = ["6", "Six"]
                case "7": variants = ["7", "Seven"]
                case "8": variants = ["8", "Eight"]
                case "9": variants = ["9", "Nine"]
                case ".": variants = ["Point", "Decimal", "."]
                default: return nil
                }
                guard let button = label(variants) else { return nil }
                result.append(PlanStep(action: "press", target: button))
            }
            if value < 0 {
                guard let sign = label(["Change Sign", "Negate", "±"]) else { return nil }
                result.append(PlanStep(action: "press", target: sign))
            }
            return result
        }

        guard let clear = label(["All Clear", "Clear", "AC"]),
              let equals = label(["Equals", "="]) else {
            return fail("The selected arithmetic app does not expose an accessible clear and equals control")
        }
        guard let left = enter(arithmetic.left), let right = enter(arithmetic.right) else {
            return fail("The selected arithmetic app is missing a keypad control for these operands")
        }
        let operatorNames: [String] = switch arithmetic.operation {
        case .add: ["Add", "Plus", "+"]
        case .subtract: ["Subtract", "Minus", "−", "-"]
        case .multiply: ["Multiply", "×", "x"]
        case .divide: ["Divide", "÷", "/"]
        }
        guard let operation = label(operatorNames) else {
            return fail("The selected arithmetic app does not expose the required operation control")
        }
        var steps = [PlanStep(action: "press", target: clear)] + left
        steps.append(PlanStep(action: "press", target: operation))
        steps += right
        steps.append(PlanStep(action: "press", target: equals, expect: arithmetic.expectedFact))
        steps.append(PlanStep(action: "done", target: "", expect: arithmetic.expectedFact))
        return Plan(steps: steps, completion: arithmetic.expectedFact)
    }
}
