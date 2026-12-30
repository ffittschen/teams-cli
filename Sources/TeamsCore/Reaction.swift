public enum ReactionKind: String, Codable, CaseIterable {
    case like, love, applause, laugh, surprised

    static let identifiers = Set(allCases.map(\.identifier))

    /// Teams' button in the React menu, or in the bar if the user dragged it there.
    var identifier: String {
        switch self {
        case .like: return "like-button"
        case .love: return "heart-button"
        case .applause: return "applause-button"
        case .laugh: return "laugh-button"
        case .surprised: return "surprised-button"
        }
    }
}

/// Teams gives no sign that a reaction was sent, so a successful press is all that can be reported.
public enum ReactionState: String, Codable {
    case pressed
    case unknown
    case ambiguous
}

public struct ReactionResult: Codable {
    public let state: ReactionState
    public let reason: String?
    /// The reaction button was pressed, whether or not the outcome is known.
    public let actionAttempted: Bool
    public let focusUnchanged: Bool?
    /// Active call windows found by the scan.
    public let windows: [Int]
    public let excludedWindows: [ExcludedWindow]
    public let success: Bool
}
