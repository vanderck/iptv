import Foundation

/// A hand-rolled argument parser.
///
/// The package deliberately has no dependencies, so this covers just the shapes
/// the CLI uses: `--flag`, `--key value`, `--key=value`, and positionals.
struct Arguments {
    /// Options that consume the following argument as their value.
    static let valueOptions: Set<String> = [
        "group", "search", "limit", "player", "timeout", "user-agent",
        "output", "concurrency", "index", "name", "sort",
    ]

    static let shortNames: [String: String] = [
        "g": "group",
        "s": "search",
        "n": "limit",
        "o": "output",
        "i": "index",
        "h": "help",
        "j": "json",
        "v": "version",
    ]

    private(set) var positionals: [String] = []
    private(set) var flags: Set<String> = []
    private(set) var values: [String: String] = [:]

    struct ParseError: Error, LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    init(_ arguments: [String]) throws {
        var index = arguments.startIndex

        while index < arguments.endIndex {
            let argument = arguments[index]
            index += 1

            guard argument.hasPrefix("-"), argument != "-", argument != "--" else {
                positionals.append(argument)
                continue
            }

            var name = argument.hasPrefix("--")
                ? String(argument.dropFirst(2))
                : String(argument.dropFirst(1))
            var inlineValue: String?

            if let separator = name.firstIndex(of: "=") {
                inlineValue = String(name[name.index(after: separator)...])
                name = String(name[name.startIndex..<separator])
            }
            if let expanded = Self.shortNames[name] {
                name = expanded
            }

            if Self.valueOptions.contains(name) {
                if let inlineValue {
                    values[name] = inlineValue
                } else if index < arguments.endIndex {
                    values[name] = arguments[index]
                    index += 1
                } else {
                    throw ParseError(message: "Option --\(name) needs a value.")
                }
            } else {
                if inlineValue != nil {
                    throw ParseError(message: "Option --\(name) does not take a value.")
                }
                flags.insert(name)
            }
        }
    }

    func has(_ flag: String) -> Bool { flags.contains(flag) }
    func value(_ name: String) -> String? { values[name] }

    func integer(_ name: String) throws -> Int? {
        guard let raw = values[name] else { return nil }
        guard let number = Int(raw) else {
            throw ParseError(message: "Option --\(name) needs a whole number, got \"\(raw)\".")
        }
        return number
    }

    func double(_ name: String) throws -> Double? {
        guard let raw = values[name] else { return nil }
        guard let number = Double(raw) else {
            throw ParseError(message: "Option --\(name) needs a number, got \"\(raw)\".")
        }
        return number
    }

    /// Rejects options the command does not understand, so a typo does not
    /// silently do the wrong thing.
    func validate(allowedFlags: Set<String>, allowedValues: Set<String>) throws {
        let globalFlags: Set<String> = ["help", "no-color", "json", "strict", "quiet"]
        let globalValues: Set<String> = ["user-agent", "timeout"]
        for flag in flags where !globalFlags.contains(flag) && !allowedFlags.contains(flag) {
            throw ParseError(message: "Unknown option --\(flag).")
        }
        for name in values.keys where !globalValues.contains(name) && !allowedValues.contains(name) {
            throw ParseError(message: "Unknown option --\(name).")
        }
    }
}
