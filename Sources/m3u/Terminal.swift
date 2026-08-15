import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// ANSI styling that turns itself off when the output is not a terminal, so
/// piping `m3u list` into another tool yields clean text.
enum Style {
    static var isEnabled: Bool = {
        if ProcessInfo.processInfo.environment["NO_COLOR"] != nil { return false }
        if ProcessInfo.processInfo.environment["TERM"] == "dumb" { return false }
        return isatty(1) == 1
    }()

    static func apply(_ codes: String, _ text: String) -> String {
        guard isEnabled else { return text }
        return "\u{1B}[\(codes)m\(text)\u{1B}[0m"
    }

    static func bold(_ text: String) -> String { apply("1", text) }
    static func dim(_ text: String) -> String { apply("2", text) }
    static func red(_ text: String) -> String { apply("31", text) }
    static func green(_ text: String) -> String { apply("32", text) }
    static func yellow(_ text: String) -> String { apply("33", text) }
    static func blue(_ text: String) -> String { apply("34", text) }
    static func cyan(_ text: String) -> String { apply("36", text) }
    static func inverse(_ text: String) -> String { apply("7", text) }
}

enum Terminal {
    /// Terminal size in (rows, columns).
    ///
    /// `ioctl` is variadic and therefore not callable from Swift, so this shells
    /// out to `stty` once and falls back to a conventional 80x24.
    static func size() -> (rows: Int, columns: Int) {
        let fallback = (rows: 24, columns: 80)

        let environment = ProcessInfo.processInfo.environment
        if let columnsText = environment["COLUMNS"], let columns = Int(columnsText),
           let rowsText = environment["LINES"], let rows = Int(rowsText),
           rows > 0, columns > 0 {
            return (rows, columns)
        }

        #if os(macOS) || os(Linux)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/stty")
        process.arguments = ["size"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let parts = (String(data: data, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: " ")
                .compactMap { Int($0) }
            if parts.count == 2, parts[0] > 0, parts[1] > 0 {
                return (parts[0], parts[1])
            }
        } catch {
            return fallback
        }
        #endif

        return fallback
    }

    /// Truncates to `width` display columns, adding an ellipsis when it cuts.
    ///
    /// Counts characters rather than grapheme widths: channel names are full of
    /// emoji and CJK text where a true width calculation would need a table, and
    /// being one column short is better than wrapping the row.
    static func truncate(_ text: String, to width: Int) -> String {
        guard width > 0 else { return "" }
        guard text.count > width else { return text }
        if width == 1 { return "…" }
        return String(text.prefix(width - 1)) + "…"
    }

    static func pad(_ text: String, to width: Int) -> String {
        let truncated = truncate(text, to: width)
        if truncated.count >= width { return truncated }
        return truncated + String(repeating: " ", count: width - truncated.count)
    }
}

/// Writes a line to standard error, for messages that should not pollute piped output.
func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}
