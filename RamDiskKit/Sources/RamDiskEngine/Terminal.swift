import Darwin
import Foundation

/// How to draw on an interactive terminal. Piped output has no `Terminal` and keeps its plain format, because scripts read it.
struct Terminal: Sendable {
    enum ColorDepth { case none, palette, full }

    enum Tone {
        case good, warning, bad, hex(UInt32)

        var hex: UInt32 {
            switch self {
            case .good: 0x34D058
            case .warning: 0xFFB020
            case .bad: 0xFF3B50
            case .hex(let value): value
            }
        }
    }

    var depth = ColorDepth.none
    var columns = 80
    var rows = 24

    /// The drawing width inside the two-space margins.
    var width: Int { min(max(columns - 4, 36), 84) }

    static func detect(environment: [String: String] = ProcessInfo.processInfo.environment) -> Terminal? {
        guard isatty(STDOUT_FILENO) == 1, environment["TERM"] != "dumb" else { return nil }
        var terminal = Terminal()
        if environment["NO_COLOR", default: ""].isEmpty {
            terminal.depth = ["truecolor", "24bit"].contains(environment["COLORTERM"]) ? .full : .palette
        }
        var size = winsize()
        if ioctl(STDOUT_FILENO, UInt(TIOCGWINSZ), &size) == 0, size.ws_col > 0, size.ws_row > 0 {
            terminal.columns = Int(size.ws_col)
            terminal.rows = Int(size.ws_row)
        }
        return terminal
    }

    func paint(_ text: String, _ tone: Tone) -> String {
        let red = Int(tone.hex >> 16 & 0xFF), green = Int(tone.hex >> 8 & 0xFF), blue = Int(tone.hex & 0xFF)
        switch depth {
        case .none: return text
        case .full: return "\u{1B}[38;2;\(red);\(green);\(blue)m\(text)\u{1B}[39m"
        case .palette:
            let level = { (value: Int) in (value * 5 + 127) / 255 }
            return "\u{1B}[38;5;\(16 + 36 * level(red) + 6 * level(green) + level(blue))m\(text)\u{1B}[39m"
        }
    }

    func bold(_ text: String) -> String { depth == .none ? text : "\u{1B}[1m\(text)\u{1B}[22m" }
    func dim(_ text: String) -> String { depth == .none ? text : "\u{1B}[2m\(text)\u{1B}[22m" }
    func done(_ text: String) -> String { paint("✓", .good) + " " + text }

    private func empty(_ count: Int) -> String {
        depth == .none ? String(repeating: "⣀", count: count) : dim(paint(String(repeating: "⣿", count: count), .hex(0x5B6270)))
    }

    /// Braille cells match the dot-matrix bar of the app. Without color, the empty part uses its own glyph.
    func bar(_ segments: [(bytes: UInt64, tone: Tone)], of capacity: UInt64, width: Int) -> String {
        let cells = Self.cells(segments.map(\.bytes), of: capacity, width: width)
        let filled = zip(cells, segments).map { count, segment in
            count == 0 ? "" : paint(String(repeating: "⣿", count: count), segment.tone)
        }.joined()
        return filled + empty(width - cells.reduce(0, +))
    }

    /// Each part that is not empty gets at least one cell, and the total never exceeds the width.
    static func cells(_ parts: [UInt64], of capacity: UInt64, width: Int) -> [Int] {
        guard capacity > 0 else { return parts.map { _ in 0 } }
        var cells = parts.map { part in
            part == 0 ? 0 : max(1, Int((min(1, Double(part) / Double(capacity)) * Double(width)).rounded()))
        }
        while cells.reduce(0, +) > width, let largest = cells.indices.max(by: { cells[$0] < cells[$1] }) {
            cells[largest] -= 1
        }
        return cells
    }

    /// A dot graph from zero to the peak, with the newest value at the right edge. Each cell holds two values and four levels.
    static func graph(_ values: [UInt64], width: Int, height: Int) -> [String] {
        let recent = values.suffix(width * 2)
        let peak = Double(max(recent.max() ?? 0, 1))
        let levels = Array(repeating: 0, count: width * 2 - recent.count) + recent.map { value in
            value == 0 ? 0 : max(1, Int((Double(value) / peak * Double(height * 4)).rounded()))
        }
        let left: [UInt32] = [0x40, 0x44, 0x46, 0x47], right: [UInt32] = [0x80, 0xA0, 0xB0, 0xB8]
        return (0..<height).map { row in
            let base = (height - 1 - row) * 4
            return String(String.UnicodeScalarView((0..<width).compactMap { column in
                let first = min(4, levels[column * 2] - base), second = min(4, levels[column * 2 + 1] - base)
                return Unicode.Scalar(0x2800 + (first > 0 ? left[first - 1] : 0) + (second > 0 ? right[second - 1] : 0))
            }))
        }
    }

    static func fit(_ text: String, _ width: Int) -> String {
        guard width > 0 else { return "" }
        if text.count > width { return text.prefix(width - 1) + "…" }
        return text + String(repeating: " ", count: width - text.count)
    }

    static func fitRight(_ text: String, _ width: Int) -> String {
        String(repeating: " ", count: max(0, width - text.count)) + text
    }

    /// Shows a spinner on stderr while a slow helper command runs.
    static func working<Value: Sendable>(
        _ label: String, on terminal: Terminal?, _ operation: () async throws -> Value
    ) async throws -> Value {
        guard terminal != nil, isatty(STDERR_FILENO) == 1 else { return try await operation() }
        let spinner = Task {
            for frame in 0... {
                guard (try? await Task.sleep(for: .milliseconds(frame == 0 ? 150 : 80))) != nil else { return }
                let glyph = Array("⣾⣽⣻⢿⡿⣟⣯⣷")[frame % 8]
                FileHandle.standardError.write(Data("\r\(glyph) \(label)".utf8))
            }
        }
        let result: Result<Value, any Error>
        do { result = .success(try await operation()) } catch { result = .failure(error) }
        spinner.cancel()
        await spinner.value
        FileHandle.standardError.write(Data("\r\u{1B}[K".utf8))
        return try result.get()
    }
}
