import Foundation
import M3UKit
import M3UPlayback

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum CLI {
    static let version = "1.0.0"

    static let knownCommands: Set<String> = [
        "list", "groups", "info", "search", "play", "check", "export", "browse", "help", "version",
    ]

    static func usage() -> String {
        """
        \(Style.bold("m3u")) — browse and play M3U/IPTV playlists

        \(Style.bold("USAGE"))
          m3u <command> <playlist> [options]
          m3u <playlist>                      same as: m3u browse <playlist>

        <playlist> is a file path, an http(s) URL, or - for standard input.

        \(Style.bold("COMMANDS"))
          browse    Interactive full-screen channel browser (default)
          list      Print entries
          groups    Print groups and how many entries each holds
          info      Summarize the playlist and report parse diagnostics
          search    Print entries matching a query
          play      Play an entry with mpv, IINA, VLC, mplayer, or ffplay
          check     Probe streams and report which ones are dead
          export    Write a filtered playlist back out as M3U

        \(Style.bold("FILTERS")) (list, search, play, check, export, browse)
          -g, --group <name>      Only entries in this group
          -s, --search <query>    Only entries matching name, group, tvg-id, or URL
          -n, --limit <count>     Stop after this many entries

        \(Style.bold("OPTIONS"))
          -i, --index <n>         play: choose the entry by its list number
              --player <name>     play/browse: mpv, iina, vlc, mplayer, or ffplay
              --fullscreen        play/browse: start the player fullscreen
          -o, --output <path>     export: write here instead of standard output
              --sort <group|name> export: sort entries before writing
              --dedupe            export: drop entries repeating an earlier URL
              --concurrency <n>   check: simultaneous probes (default 8)
              --only-dead         check: print only entries that failed
              --fail-on-dead      check: exit non-zero when an entry fails
              --timeout <seconds> Network timeout (default 30)
              --user-agent <ua>   User-Agent for playlist and probe requests
              --strict            Treat playlist problems as fatal
          -j, --json              Machine-readable output
              --no-color          Disable ANSI colors
          -h, --help              Show this help
          -v, --version           Show the version

        \(Style.bold("EXAMPLES"))
          m3u browse ~/iptv.m3u
          m3u list https://example.com/list.m3u --group News --limit 20
          m3u play iptv.m3u --search "bbc one" --fullscreen
          m3u check iptv.m3u --only-dead --fail-on-dead
          m3u export iptv.m3u --group Sports --dedupe -o sports.m3u
        """
    }

    // MARK: - Dispatch

    static func run() async -> Int32 {
        let raw = Array(CommandLine.arguments.dropFirst())

        let arguments: Arguments
        do {
            arguments = try Arguments(raw)
        } catch {
            printError(Style.red("error: ") + error.localizedDescription)
            printError("Run `m3u --help` for usage.")
            return 2
        }

        if arguments.has("no-color") { Style.isEnabled = false }

        if arguments.has("version") {
            print("m3u \(version)")
            return 0
        }
        if arguments.has("help") || arguments.positionals.isEmpty {
            print(usage())
            return arguments.positionals.isEmpty && !arguments.has("help") ? 2 : 0
        }

        var positionals = arguments.positionals
        var command = positionals[0]
        if knownCommands.contains(command) {
            positionals.removeFirst()
        } else {
            // `m3u playlist.m3u` should just open the browser.
            command = "browse"
        }

        if command == "help" {
            print(usage())
            return 0
        }
        if command == "version" {
            print("m3u \(version)")
            return 0
        }

        guard let sourceArgument = positionals.first else {
            printError(Style.red("error: ") + "\(command) needs a playlist path or URL.")
            return 2
        }
        let extraPositionals = Array(positionals.dropFirst())

        do {
            switch command {
            case "list":
                try await list(sourceArgument, arguments, query: nil)
            case "search":
                guard let query = extraPositionals.first ?? arguments.value("search") else {
                    printError(Style.red("error: ") + "search needs a query.")
                    return 2
                }
                try await list(sourceArgument, arguments, query: query)
            case "groups":
                try await groups(sourceArgument, arguments)
            case "info":
                try await info(sourceArgument, arguments)
            case "play":
                return try await play(sourceArgument, arguments, extra: extraPositionals)
            case "check":
                return try await check(sourceArgument, arguments)
            case "export":
                try await export(sourceArgument, arguments)
            case "browse":
                return try await browse(sourceArgument, arguments)
            default:
                printError(Style.red("error: ") + "Unknown command \"\(command)\".")
                return 2
            }
            return 0
        } catch let error as Arguments.ParseError {
            printError(Style.red("error: ") + error.message)
            return 2
        } catch {
            printError(Style.red("error: ") + describe(error))
            return 1
        }
    }

    static func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: - Loading

    static func loadResult(_ sourceArgument: String, _ arguments: Arguments) async throws -> ParseResult {
        let source = PlaylistSource(argument: sourceArgument)
        var parserOptions = M3UParser.Options()
        parserOptions.strict = arguments.has("strict")

        var loader = PlaylistLoader(parserOptions: parserOptions)
        if let timeout = try arguments.double("timeout") { loader.timeout = timeout }
        if let userAgent = arguments.value("user-agent") { loader.userAgent = userAgent }

        return try await loader.loadWithDiagnostics(source)
    }

    /// Applies `--group`, `--search`, and `--limit` in that order.
    static func filter(_ items: [PlaylistItem], _ arguments: Arguments, query: String?) throws -> [PlaylistItem] {
        var result = items

        if let group = arguments.value("group") {
            result = result.filter { $0.group?.caseInsensitiveCompare(group) == .orderedSame }
        }
        if let query = query ?? arguments.value("search") {
            result = result.filter { $0.matches(query) }
        }
        if let limit = try arguments.integer("limit"), limit >= 0 {
            result = Array(result.prefix(limit))
        }
        return result
    }

    static func reportDiagnostics(_ result: ParseResult, quiet: Bool) {
        guard !quiet, !result.diagnostics.isEmpty else { return }
        let errors = result.errors.count
        let warnings = result.warnings.count
        var parts: [String] = []
        if errors > 0 { parts.append(Style.red("\(errors) error(s)")) }
        if warnings > 0 { parts.append(Style.yellow("\(warnings) warning(s)")) }
        guard !parts.isEmpty else { return }
        printError(Style.dim("playlist: ") + parts.joined(separator: ", ") + Style.dim(" (see `m3u info` for details)"))
    }

    // MARK: - list / search

    static func list(_ sourceArgument: String, _ arguments: Arguments, query: String?) async throws {
        try arguments.validate(
            allowedFlags: [],
            allowedValues: ["group", "search", "limit"]
        )

        let result = try await loadResult(sourceArgument, arguments)
        let items = try filter(result.playlist.items, arguments, query: query)

        if arguments.has("json") {
            try emitJSON(items.map(ItemDTO.init))
            return
        }

        reportDiagnostics(result, quiet: arguments.has("quiet"))

        guard !items.isEmpty else {
            printError("No entries matched.")
            return
        }

        let columns = Terminal.size().columns
        let indexWidth = max(3, String(items.count).count)
        let groupWidth = min(24, max(8, columns / 4))
        let nameWidth = max(12, columns - indexWidth - groupWidth - 12)

        for (offset, item) in items.enumerated() {
            let number = Style.dim(String(format: "%\(indexWidth)d", offset + 1))
            let name = Terminal.pad(item.displayName, to: nameWidth)
            let group = Style.cyan(Terminal.pad(item.group ?? "—", to: groupWidth))
            let badge = item.isLive
                ? Style.green("live")
                : Style.dim(formatDuration(item.duration))
            print("\(number)  \(name)  \(group)  \(badge)")
        }
    }

    // MARK: - groups

    static func groups(_ sourceArgument: String, _ arguments: Arguments) async throws {
        try arguments.validate(allowedFlags: [], allowedValues: [])

        let result = try await loadResult(sourceArgument, arguments)
        let playlist = result.playlist
        let counts = playlist.groupCounts
        let ungrouped = playlist.items.filter { $0.group == nil }.count

        if arguments.has("json") {
            var payload = playlist.groups.map { GroupDTO(name: $0, count: counts[$0] ?? 0) }
            if ungrouped > 0 { payload.append(GroupDTO(name: nil, count: ungrouped)) }
            try emitJSON(payload)
            return
        }

        reportDiagnostics(result, quiet: arguments.has("quiet"))

        guard !playlist.groups.isEmpty || ungrouped > 0 else {
            printError("The playlist has no groups.")
            return
        }

        let width = min(48, max(playlist.groups.map(\.count).max() ?? 8, 8))
        for group in playlist.groups {
            print("\(Terminal.pad(group, to: width))  \(Style.dim(String(counts[group] ?? 0)))")
        }
        if ungrouped > 0 {
            print("\(Terminal.pad("(ungrouped)", to: width))  \(Style.dim(String(ungrouped)))")
        }
    }

    // MARK: - info

    static func info(_ sourceArgument: String, _ arguments: Arguments) async throws {
        try arguments.validate(allowedFlags: [], allowedValues: [])

        let result = try await loadResult(sourceArgument, arguments)
        let playlist = result.playlist
        let live = playlist.items.filter(\.isLive).count
        let uniqueURLs = Set(playlist.items.map { $0.url.absoluteString }).count
        let withLogos = playlist.items.filter { $0.logoURL != nil }.count
        let withEPGID = playlist.items.filter { ($0.attributes.tvgID?.isEmpty == false) }.count

        if arguments.has("json") {
            try emitJSON(InfoDTO(
                source: sourceArgument,
                title: playlist.title,
                entries: playlist.items.count,
                live: live,
                onDemand: playlist.items.count - live,
                groups: playlist.groups.count,
                uniqueURLs: uniqueURLs,
                withLogos: withLogos,
                withEPGID: withEPGID,
                epgURLs: playlist.epgURLs.map(\.absoluteString),
                diagnostics: result.diagnostics.map(DiagnosticDTO.init)
            ))
            return
        }

        func row(_ label: String, _ value: String) {
            print("\(Style.dim(Terminal.pad(label + ":", to: 16)))\(value)")
        }

        row("Source", sourceArgument)
        if let title = playlist.title { row("Title", title) }
        row("Entries", "\(playlist.items.count)  (\(live) live, \(playlist.items.count - live) on demand)")
        row("Groups", String(playlist.groups.count))
        if uniqueURLs != playlist.items.count {
            row("Unique URLs", "\(uniqueURLs)  \(Style.yellow("(\(playlist.items.count - uniqueURLs) duplicate(s))"))")
        } else {
            row("Unique URLs", String(uniqueURLs))
        }
        row("With logos", "\(withLogos) / \(playlist.items.count)")
        row("With tvg-id", "\(withEPGID) / \(playlist.items.count)")
        for (offset, url) in playlist.epgURLs.enumerated() {
            row(offset == 0 ? "EPG" : "", url.absoluteString)
        }

        if result.diagnostics.isEmpty {
            row("Problems", Style.green("none"))
        } else {
            row("Problems", "\(result.errors.count) error(s), \(result.warnings.count) warning(s)")
            for diagnostic in result.diagnostics.prefix(20) {
                let severity = diagnostic.severity == .error
                    ? Style.red("error")
                    : Style.yellow("warning")
                print("  \(Style.dim("line \(diagnostic.line)"))  \(severity)  \(diagnostic.message)")
            }
            if result.diagnostics.count > 20 {
                print("  \(Style.dim("… and \(result.diagnostics.count - 20) more"))")
            }
        }
    }

    // MARK: - play

    static func play(_ sourceArgument: String, _ arguments: Arguments, extra: [String]) async throws -> Int32 {
        try arguments.validate(
            allowedFlags: ["fullscreen"],
            allowedValues: ["group", "search", "limit", "index", "player"]
        )

        #if os(macOS) || os(Linux)
        let result = try await loadResult(sourceArgument, arguments)
        let items = try filter(result.playlist.items, arguments, query: extra.first)

        guard !items.isEmpty else {
            printError("No entries matched.")
            return 1
        }

        let chosen: PlaylistItem
        if let index = try arguments.integer("index") {
            guard index >= 1, index <= items.count else {
                printError(Style.red("error: ") + "--index must be between 1 and \(items.count).")
                return 2
            }
            chosen = items[index - 1]
        } else {
            chosen = items[0]
            if items.count > 1, !arguments.has("quiet") {
                printError(Style.dim("\(items.count) entries matched; playing the first. Use --index to choose."))
            }
        }

        let flavor = try resolvePlayerFlavor(arguments)
        let engine = try ExternalPlayerEngine(
            preferring: flavor,
            fullscreen: arguments.has("fullscreen")
        )

        if !arguments.has("quiet") {
            print("\(Style.bold(chosen.displayName))  \(Style.dim("via \(engine.player.name)"))")
            print(Style.dim(chosen.url.absoluteString))
        }

        try engine.playAndWait(chosen)
        return 0
        #else
        throw PlaybackError.unsupportedPlatform(
            reason: "Launching an external player requires macOS or Linux."
        )
        #endif
    }

    #if os(macOS) || os(Linux)
    static func resolvePlayerFlavor(_ arguments: Arguments) throws -> ExternalPlayer.Flavor? {
        guard let name = arguments.value("player") else { return nil }
        guard let flavor = ExternalPlayer.Flavor(rawValue: name.lowercased()) else {
            throw Arguments.ParseError(
                message: "Unknown player \"\(name)\". Choose one of: "
                    + ExternalPlayer.Flavor.allCases.map(\.rawValue).joined(separator: ", ")
            )
        }
        return flavor
    }
    #endif

    // MARK: - check

    static func check(_ sourceArgument: String, _ arguments: Arguments) async throws -> Int32 {
        try arguments.validate(
            allowedFlags: ["only-dead", "fail-on-dead"],
            allowedValues: ["group", "search", "limit", "concurrency"]
        )

        let result = try await loadResult(sourceArgument, arguments)
        let items = try filter(result.playlist.items, arguments, query: nil)

        guard !items.isEmpty else {
            printError("No entries matched.")
            return 1
        }

        var probe = StreamProbe()
        if let timeout = try arguments.double("timeout") { probe.timeout = timeout }
        if let concurrency = try arguments.integer("concurrency") { probe.concurrency = max(1, concurrency) }
        if let userAgent = arguments.value("user-agent") { probe.userAgent = userAgent }

        let json = arguments.has("json")
        let onlyDead = arguments.has("only-dead")
        let nameWidth = max(12, min(48, Terminal.size().columns - 32))

        let reports = await probe.probe(items) { report in
            guard !json else { return }
            if onlyDead, report.status.isOK { return }
            let name = Terminal.pad(report.item.displayName, to: nameWidth)
            let latency = report.latency.map { String(format: "%6.0fms", $0 * 1000) } ?? "      —"
            print("\(statusBadge(report.status))  \(name)  \(Style.dim(latency))")
        }

        let failures = reports.filter { !$0.status.isOK }

        if json {
            try emitJSON(reports.map(CheckDTO.init))
        } else if !arguments.has("quiet") {
            let ok = reports.count - failures.count
            let summary = "\(ok)/\(reports.count) reachable"
            printError(failures.isEmpty ? Style.green(summary) : Style.yellow(summary))
        }

        return (arguments.has("fail-on-dead") && !failures.isEmpty) ? 1 : 0
    }

    static func statusBadge(_ status: StreamProbe.Status) -> String {
        switch status {
        case .ok: return Style.green("  ok ")
        case .redirected: return Style.blue(" 3xx ")
        case .unavailable: return Style.red("dead ")
        case .failed: return Style.red("fail ")
        case .skipped: return Style.dim("skip ")
        }
    }

    // MARK: - export

    static func export(_ sourceArgument: String, _ arguments: Arguments) async throws {
        try arguments.validate(
            allowedFlags: ["dedupe"],
            allowedValues: ["group", "search", "limit", "output", "sort"]
        )

        let result = try await loadResult(sourceArgument, arguments)
        var playlist = result.playlist
        playlist.items = try filter(playlist.items, arguments, query: nil)

        if arguments.has("dedupe") {
            playlist = playlist.deduplicatedByURL()
        }
        switch arguments.value("sort") {
        case "group":
            playlist = playlist.sortedByGroupAndName()
        case "name":
            playlist.items.sort {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
        case let other?:
            throw Arguments.ParseError(message: "Unknown --sort value \"\(other)\"; use group or name.")
        case nil:
            break
        }

        let text = playlist.m3uText()
        if let path = arguments.value("output") {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            try text.write(to: url, atomically: true, encoding: .utf8)
            if !arguments.has("quiet") {
                printError(Style.green("wrote ") + "\(playlist.items.count) entries to \(url.path)")
            }
        } else {
            print(text, terminator: "")
        }
    }

    // MARK: - browse

    static func browse(_ sourceArgument: String, _ arguments: Arguments) async throws -> Int32 {
        try arguments.validate(
            allowedFlags: ["fullscreen"],
            allowedValues: ["group", "search", "limit", "player"]
        )

        #if os(macOS) || os(Linux)
        guard isatty(0) == 1, isatty(1) == 1 else {
            printError(Style.red("error: ") + "browse needs an interactive terminal; try `m3u list` instead.")
            return 2
        }

        let result = try await loadResult(sourceArgument, arguments)
        let items = try filter(result.playlist.items, arguments, query: nil)
        guard !items.isEmpty else {
            printError("No entries matched.")
            return 1
        }

        let flavor = try resolvePlayerFlavor(arguments)
        let engine: ExternalPlayerEngine
        do {
            engine = try ExternalPlayerEngine(
                preferring: flavor,
                fullscreen: arguments.has("fullscreen")
            )
        } catch {
            printError(Style.red("error: ") + describe(error))
            return 1
        }

        let browser = InteractiveBrowser(
            title: result.playlist.title ?? sourceArgument,
            items: items,
            engine: engine
        )
        browser.run()
        return 0
        #else
        printError(Style.red("error: ") + "browse requires macOS or Linux.")
        return 2
        #endif
    }

    // MARK: - Formatting

    static func formatDuration(_ duration: TimeInterval?) -> String {
        guard let duration, duration > 0 else { return "—" }
        let total = Int(duration.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    static func emitJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    }
}

// MARK: - JSON shapes

struct ItemDTO: Encodable {
    var title: String
    var url: String
    var group: String?
    var live: Bool
    var duration: TimeInterval?
    var tvgID: String?
    var tvgName: String?
    var logo: String?
    var headers: [String: String]?

    init(_ item: PlaylistItem) {
        title = item.displayName
        url = item.url.absoluteString
        group = item.group
        live = item.isLive
        duration = item.duration
        tvgID = item.attributes.tvgID
        tvgName = item.attributes.tvgName
        logo = item.attributes.tvgLogo
        headers = item.httpHeaders.isEmpty ? nil : item.httpHeaders
    }
}

struct GroupDTO: Encodable {
    var name: String?
    var count: Int
}

struct DiagnosticDTO: Encodable {
    var severity: String
    var line: Int
    var message: String

    init(_ diagnostic: Diagnostic) {
        severity = diagnostic.severity.rawValue
        line = diagnostic.line
        message = diagnostic.message
    }
}

struct InfoDTO: Encodable {
    var source: String
    var title: String?
    var entries: Int
    var live: Int
    var onDemand: Int
    var groups: Int
    var uniqueURLs: Int
    var withLogos: Int
    var withEPGID: Int
    var epgURLs: [String]
    var diagnostics: [DiagnosticDTO]
}

struct CheckDTO: Encodable {
    var title: String
    var url: String
    var status: String
    var ok: Bool
    var latencyMilliseconds: Int?

    init(_ report: StreamProbe.Report) {
        title = report.item.displayName
        url = report.item.url.absoluteString
        status = report.status.description
        ok = report.status.isOK
        latencyMilliseconds = report.latency.map { Int(($0 * 1000).rounded()) }
    }
}
