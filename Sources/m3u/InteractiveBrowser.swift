import Foundation
import M3UKit
import M3UPlayback

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

#if os(macOS) || os(Linux)

/// Puts the terminal into character-at-a-time mode and, importantly, puts it back.
enum RawMode {
    private static var saved = termios()
    private static var isActive = false

    static func enable() {
        guard !isActive else { return }
        var term = termios()
        guard tcgetattr(0, &term) == 0 else { return }
        saved = term
        // Only echo and line buffering are cleared; ISIG stays on so Ctrl-C
        // still works, and the handler below restores the terminal when it does.
        term.c_lflag &= ~(tcflag_t(ECHO) | tcflag_t(ICANON))
        guard tcsetattr(0, TCSAFLUSH, &term) == 0 else { return }
        isActive = true
    }

    static func disable() {
        guard isActive else { return }
        _ = tcsetattr(0, TCSAFLUSH, &saved)
        isActive = false
    }

    /// Restores the terminal if the user interrupts while the browser is up.
    static func installInterruptHandler() {
        _ = signal(SIGINT) { _ in
            RawMode.disable()
            print(Screen.showCursor + Screen.leaveAlternate, terminator: "")
            _exit(130)
        }
    }
}

/// ANSI screen control sequences.
enum Screen {
    static let clear = "\u{1B}[2J"
    static let home = "\u{1B}[H"
    static let clearLine = "\u{1B}[2K"
    static let hideCursor = "\u{1B}[?25l"
    static let showCursor = "\u{1B}[?25h"
    static let enterAlternate = "\u{1B}[?1049h"
    static let leaveAlternate = "\u{1B}[?1049l"

    static func moveTo(row: Int, column: Int = 1) -> String {
        "\u{1B}[\(row);\(column)H"
    }

    static func write(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }
}

enum Key {
    case byte(UInt8)
    case up, down, left, right
    case pageUp, pageDown, home, end
    case enter, escape, backspace
    case endOfInput

    /// The ASCII character for a plain byte, for readable key handling.
    var character: Character? {
        if case let .byte(value) = self, value < 0x80 {
            return Character(UnicodeScalar(value))
        }
        return nil
    }
}

/// Reads one key, decoding the escape sequences terminals send for arrows.
func readKey() -> Key {
    var byte: UInt8 = 0
    guard read(0, &byte, 1) == 1 else { return .endOfInput }

    switch byte {
    case 0x0A, 0x0D:
        return .enter
    case 0x7F, 0x08:
        return .backspace
    case 0x1B:
        break  // escape sequence, or a bare Escape key
    default:
        return .byte(byte)
    }

    // A lone Escape has no bytes behind it; a sequence arrives all at once.
    guard hasPendingInput(milliseconds: 25), read(0, &byte, 1) == 1 else { return .escape }
    guard byte == 0x5B || byte == 0x4F else { return .escape }  // '[' or 'O'

    guard read(0, &byte, 1) == 1 else { return .escape }
    switch byte {
    case 0x41: return .up      // A
    case 0x42: return .down    // B
    case 0x43: return .right   // C
    case 0x44: return .left    // D
    case 0x48: return .home    // H
    case 0x46: return .end     // F
    case 0x35, 0x36, 0x31, 0x34:  // 5~ 6~ 1~ 4~
        var terminator: UInt8 = 0
        _ = read(0, &terminator, 1)  // consume the '~'
        switch byte {
        case 0x35: return .pageUp
        case 0x36: return .pageDown
        case 0x31: return .home
        default: return .end
        }
    default:
        return .escape
    }
}

/// `poll` on stdin, used to tell a bare Escape from an escape sequence.
func hasPendingInput(milliseconds: Int32) -> Bool {
    var descriptor = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
    return poll(&descriptor, 1, milliseconds) > 0
}

/// A full-screen channel browser.
final class InteractiveBrowser {
    private let title: String
    private let allItems: [PlaylistItem]
    private let engine: ExternalPlayerEngine

    private var items: [PlaylistItem]
    private var selection = 0
    private var scroll = 0
    private var query = ""
    private var groupFilter: String?
    private var status: String
    private var size: (rows: Int, columns: Int)

    init(title: String, items: [PlaylistItem], engine: ExternalPlayerEngine) {
        self.title = title
        self.allItems = items
        self.items = items
        self.engine = engine
        self.size = Terminal.size()
        self.status = "Enter plays with \(engine.player.name)."
    }

    private var visibleRows: Int { max(1, size.rows - 3) }
    private var currentItem: PlaylistItem? {
        items.indices.contains(selection) ? items[selection] : nil
    }

    func run() {
        RawMode.installInterruptHandler()
        RawMode.enable()
        Screen.write(Screen.enterAlternate + Screen.hideCursor)
        defer {
            Screen.write(Screen.showCursor + Screen.leaveAlternate)
            RawMode.disable()
        }

        render()
        loop: while true {
            let key = readKey()
            switch key {
            case .endOfInput:
                break loop
            case .down:
                move(by: 1)
            case .up:
                move(by: -1)
            case .pageDown:
                move(by: visibleRows)
            case .pageUp:
                move(by: -visibleRows)
            case .home:
                move(to: 0)
            case .end:
                move(to: items.count - 1)
            case .enter:
                playSelected()
            case .escape:
                if query.isEmpty, groupFilter == nil { break loop }
                clearFilters()
            case .backspace:
                clearFilters()
            case .byte:
                guard let character = key.character else { break }
                switch character {
                case "q":
                    break loop
                case "j":
                    move(by: 1)
                case "k":
                    move(by: -1)
                case " ":
                    move(by: visibleRows)
                case "b":
                    move(by: -visibleRows)
                case "g":
                    move(to: 0)
                case "G":
                    move(to: items.count - 1)
                case "/":
                    if let entered = prompt("search: ", initial: query) {
                        query = entered
                        applyFilters()
                    }
                case "f":
                    if let entered = prompt("group: ", initial: groupFilter ?? "") {
                        groupFilter = entered.isEmpty ? nil : entered
                        applyFilters()
                    }
                case "c":
                    clearFilters()
                case "i":
                    showDetails()
                case "r":
                    size = Terminal.size()
                    status = "Resized to \(size.columns)x\(size.rows)."
                case "?":
                    showHelp()
                default:
                    break
                }
            default:
                break
            }
            render()
        }
    }

    // MARK: - Selection

    private func move(by delta: Int) {
        move(to: selection + delta)
    }

    private func move(to index: Int) {
        guard !items.isEmpty else {
            selection = 0
            scroll = 0
            return
        }
        selection = min(max(index, 0), items.count - 1)
        if selection < scroll {
            scroll = selection
        } else if selection >= scroll + visibleRows {
            scroll = selection - visibleRows + 1
        }
        scroll = max(0, min(scroll, max(0, items.count - visibleRows)))
    }

    private func applyFilters() {
        items = allItems.filter { item in
            if let groupFilter, !groupFilter.isEmpty {
                let group = item.group ?? ""
                guard group.range(of: groupFilter, options: [.caseInsensitive, .diacriticInsensitive]) != nil else {
                    return false
                }
            }
            return query.isEmpty ? true : item.matches(query)
        }
        selection = 0
        scroll = 0
        status = items.isEmpty ? "Nothing matched." : "\(items.count) of \(allItems.count) entries."
    }

    private func clearFilters() {
        guard !query.isEmpty || groupFilter != nil else { return }
        query = ""
        groupFilter = nil
        applyFilters()
        status = "Filters cleared."
    }

    // MARK: - Playback

    private func playSelected() {
        guard let item = currentItem else { return }

        Screen.write(Screen.showCursor + Screen.leaveAlternate)
        RawMode.disable()

        print("\(Style.bold("▶ " + item.displayName))")
        print(Style.dim(item.url.absoluteString))
        print(Style.dim("Playing via \(engine.player.name). Quit the player to return."))

        do {
            try engine.playAndWait(item)
            status = "Finished \(item.displayName)."
        } catch {
            status = Style.red("Playback failed: ") + CLI.describe(error)
        }

        RawMode.enable()
        Screen.write(Screen.enterAlternate + Screen.hideCursor)
    }

    // MARK: - Rendering

    private func render() {
        var output = Screen.clear + Screen.home
        output += headerLine() + "\n"

        let width = size.columns
        if items.isEmpty {
            output += Style.dim("  no entries match the current filters") + "\n"
        } else {
            let start = min(scroll, max(0, items.count - 1))
            let upperBound = min(start + visibleRows, items.count)
            for index in start..<upperBound {
                output += row(for: items[index], index: index, width: width) + "\n"
            }
        }

        output += Screen.moveTo(row: size.rows - 1) + Screen.clearLine
        output += Terminal.truncate(status, to: width) + "\n"
        output += Screen.clearLine + helpLine()
        Screen.write(output)
    }

    private func headerLine() -> String {
        var left = Style.bold(Terminal.truncate(title, to: max(10, size.columns / 2)))
        if let groupFilter { left += Style.cyan(" [\(groupFilter)]") }
        if !query.isEmpty { left += Style.yellow(" /\(query)") }

        let position = items.isEmpty ? "0/0" : "\(selection + 1)/\(items.count)"
        return left + " " + Style.dim(position)
    }

    private func row(for item: PlaylistItem, index: Int, width: Int) -> String {
        let isSelected = index == selection
        let numberWidth = max(3, String(items.count).count)
        let groupWidth = min(20, max(6, width / 5))
        let nameWidth = max(10, width - numberWidth - groupWidth - 15)

        // A caret marks the selection so the browser stays usable with --no-color.
        let marker = isSelected ? "▸" : " "
        let number = String(format: "%\(numberWidth)d", index + 1)
        let name = Terminal.pad(item.displayName, to: nameWidth)
        let group = Terminal.pad(item.group ?? "—", to: groupWidth)
        let badge = Terminal.pad(item.isLive ? "live" : CLI.formatDuration(item.duration), to: 7)

        if isSelected {
            return Style.inverse(Terminal.truncate("\(marker) \(number)  \(name)  \(group)  \(badge)", to: width))
        }
        return "\(marker) " + Style.dim(number) + "  " + name + "  " + Style.cyan(group) + "  "
            + (item.isLive ? Style.green(badge) : Style.dim(badge))
    }

    private func helpLine() -> String {
        let help = "j/k move · enter play · / search · f group · c clear · i info · ? help · q quit"
        return Style.dim(Terminal.truncate(help, to: size.columns))
    }

    // MARK: - Overlays

    private func showDetails() {
        guard let item = currentItem else { return }

        var lines: [String] = [Style.bold(item.displayName), ""]
        lines.append(Style.dim("URL:        ") + item.url.absoluteString)
        lines.append(Style.dim("Group:      ") + (item.group ?? "—"))
        lines.append(Style.dim("Kind:       ") + (item.isLive ? "live" : CLI.formatDuration(item.duration)))
        if let tvgID = item.attributes.tvgID { lines.append(Style.dim("tvg-id:     ") + tvgID) }
        if let logo = item.attributes.tvgLogo { lines.append(Style.dim("Logo:       ") + logo) }
        if let number = item.attributes.channelNumber { lines.append(Style.dim("Channel:    ") + number) }
        for (name, value) in item.httpHeaders.sorted(by: { $0.key < $1.key }) {
            lines.append(Style.dim("Header:     ") + "\(name): \(value)")
        }
        for option in item.vlcOptions {
            lines.append(Style.dim("VLC option: ") + "\(option.key)=\(option.value)")
        }
        for property in item.kodiProperties {
            lines.append(Style.dim("Kodi prop:  ") + "\(property.key)=\(property.value)")
        }
        lines.append(Style.dim("Source:     ") + "line \(item.sourceLine)")

        overlay(lines)
    }

    private func showHelp() {
        overlay([
            Style.bold("Keys"),
            "",
            "  j / ↓        move down",
            "  k / ↑        move up",
            "  space / b    page down / up",
            "  g / G        first / last entry",
            "  enter        play the selected entry",
            "  /            filter by name, group, tvg-id, or URL",
            "  f            filter by group",
            "  c            clear filters",
            "  i            show entry details",
            "  r            re-read the terminal size",
            "  q / esc      quit",
        ])
    }

    private func overlay(_ lines: [String]) {
        var output = Screen.clear + Screen.home
        for line in lines.prefix(max(1, size.rows - 2)) {
            output += Terminal.truncate(line, to: size.columns) + "\n"
        }
        output += Screen.moveTo(row: size.rows) + Style.dim("press any key")
        Screen.write(output)
        _ = readKey()
    }

    // MARK: - Prompt

    /// Reads a line at the bottom of the screen, returning `nil` if cancelled.
    ///
    /// Input is collected as UTF-8 bytes so channel names with non-ASCII
    /// characters can be typed and deleted correctly.
    private func prompt(_ label: String, initial: String) -> String? {
        var bytes = Array(initial.utf8)

        while true {
            let text = String(decoding: bytes, as: UTF8.self)
            Screen.write(
                Screen.moveTo(row: size.rows) + Screen.clearLine
                    + Style.bold(label) + text + Screen.showCursor
            )

            let key = readKey()
            switch key {
            case .enter:
                Screen.write(Screen.hideCursor)
                return String(decoding: bytes, as: UTF8.self)
            case .escape, .endOfInput:
                Screen.write(Screen.hideCursor)
                return nil
            case .backspace:
                while let last = bytes.last, last & 0xC0 == 0x80 {
                    bytes.removeLast()
                }
                if !bytes.isEmpty { bytes.removeLast() }
            case let .byte(value):
                bytes.append(value)
            default:
                break
            }
        }
    }
}

#endif
