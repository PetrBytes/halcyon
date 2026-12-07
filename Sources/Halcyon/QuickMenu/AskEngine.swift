import AppKit
import Foundation

/// Where the quick menu's Ask box sends what you type.
///
/// Claude and ChatGPT open with the text typed in, ready to send. Claude Code and a Shortcut
/// run on this Mac and answer right in the menu: Claude Code can act on the Mac within the
/// permissions you give it, and a Shortcut can use Siri's actions or Apple Intelligence ("Use
/// Model"), or do anything else Shortcuts can.
enum AskEngine: String, CaseIterable, Identifiable {
    case claude
    case chatGPT
    case claudeCode
    case shortcut

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: return "Claude"
        case .chatGPT: return "ChatGPT"
        case .claudeCode: return "Claude Code"
        case .shortcut: return "A Shortcut"
        }
    }

    /// What it does, for Settings.
    var summary: String {
        switch self {
        case .claude: return "Opens the Claude app (or claude.ai) with your words typed in."
        case .chatGPT: return "Opens ChatGPT with your words typed in."
        case .claudeCode: return "Runs Claude Code on this Mac and shows its answer here. It can act on your Mac within the permissions you give it."
        case .shortcut: return "Runs a Shortcut of yours with your words as its input and shows what it returns. Use Siri's actions, Apple Intelligence (Use Model) or anything Shortcuts can do."
        }
    }

    var symbol: String {
        switch self {
        case .claude: return "sparkles"
        case .chatGPT: return "bubble.left.and.text.bubble.right"
        case .claudeCode: return "terminal"
        case .shortcut: return "square.2.layers.3d"
        }
    }

    @MainActor var placeholder: String {
        switch self {
        case .claude, .chatGPT, .claudeCode: return "Ask \(title)…"
        case .shortcut: return QuickMenu.askShortcut.isEmpty ? "Pick a Shortcut in Settings" : "Ask \(QuickMenu.askShortcut)…"
        }
    }

    /// Hands the text to another app instead of answering in the menu.
    var opensInBrowser: Bool { self == .claude || self == .chatGPT }

    func open(_ text: String) {
        let q = Self.encode(text)
        switch self {
        case .claude:
            // The Claude app opens claude:// links with the prompt filled in, waiting for Send.
            if let app = URL(string: "claude://claude.ai/new?q=\(q)"),
               NSWorkspace.shared.urlForApplication(toOpen: app) != nil {
                NSWorkspace.shared.open(app)
            } else if let web = URL(string: "https://claude.ai/new?q=\(q)") {
                NSWorkspace.shared.open(web)
            }
        case .chatGPT:
            if let web = URL(string: "https://chatgpt.com/?q=\(q)") { NSWorkspace.shared.open(web) }
        case .claudeCode, .shortcut:
            break
        }
    }

    struct Failure: Error, Equatable {
        let message: String
    }

    /// Runs Claude Code or the chosen Shortcut and returns what it printed.
    @MainActor func run(_ text: String) async -> Result<String, Failure> {
        switch self {
        case .claudeCode:
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            guard let claude = ProcessRunner.find("claude", in: ["\(home)/.claude/local/claude", "\(home)/.local/bin/claude",
                                                                "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]) else {
                return .failure(Failure(message: "Claude Code isn't installed on this Mac. Install it from claude.com/claude-code, or choose another way to ask in Settings › Quick Menu."))
            }
            let extra = QuickMenu.claudeCodeArguments.split(whereSeparator: \.isWhitespace).map(String.init)
            let result = await ProcessRunner.run(claude, ["-p", text] + extra, timeout: 180)
            if result.timedOut { return .failure(Failure(message: "Claude Code took longer than three minutes, so Halcyon stopped it.")) }
            guard result.succeeded else {
                return .failure(Failure(message: result.message.isEmpty ? "Claude Code stopped with an error." : result.message))
            }
            return .success(result.output.trimmingCharacters(in: .whitespacesAndNewlines))

        case .shortcut:
            let name = QuickMenu.askShortcut
            guard !name.isEmpty else {
                return .failure(Failure(message: "Choose which Shortcut to ask in Settings › Quick Menu."))
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("halcyon-ask-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let input = folder.appendingPathComponent("question.txt")
            let output = folder.appendingPathComponent("answer.txt")
            do { try Data(text.utf8).write(to: input) } catch {
                return .failure(Failure(message: "Couldn't hand the text to Shortcuts: \(error.localizedDescription)"))
            }
            let result = await ProcessRunner.run("/usr/bin/shortcuts",
                                                 ["run", name, "--input-path", input.path,
                                                  "--output-path", output.path, "--output-type", "public.plain-text"],
                                                 timeout: 120)
            if result.timedOut { return .failure(Failure(message: "\(name) took longer than two minutes, so Halcyon stopped it.")) }
            guard result.succeeded else {
                return .failure(Failure(message: result.message.isEmpty ? "\(name) stopped with an error." : result.message))
            }
            let answer = (try? String(contentsOf: output, encoding: .utf8)) ?? result.output
            return .success(answer.trimmingCharacters(in: .whitespacesAndNewlines))

        case .claude, .chatGPT:
            open(text)
            return .success("")
        }
    }

    /// Percent-encodes everything but unreserved ASCII, so &, + and # in the text survive.
    static func encode(_ text: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}

/// The Shortcuts on this Mac, for pinning and for the Ask box.
enum ShortcutsLibrary {
    /// Names of every Shortcut (`shortcuts list`). Empty if Shortcuts isn't available.
    static func names() async -> [String] {
        let result = await ProcessRunner.run("/usr/bin/shortcuts", ["list"], timeout: 15)
        guard result.succeeded else { return [] }
        return result.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Runs a Shortcut with no input, as its tile in the quick menu does.
    static func run(_ name: String) async -> ProcessRunner.Result {
        await ProcessRunner.run("/usr/bin/shortcuts", ["run", name], timeout: 120)
    }
}
