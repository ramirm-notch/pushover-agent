import Foundation

public enum Host: String, CaseIterable, Identifiable, Codable, Sendable {
    case codex, claude, cursor, gemini, chatgpt
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .cursor: "Cursor"
        case .gemini: "Gemini CLI"
        case .chatgpt: "ChatGPT"
        }
    }

    public var integration: Host { self == .chatgpt ? .codex : self }
}
