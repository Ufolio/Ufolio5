import Foundation

/// Settings › Tabs › Automatically close tabs, as in Safari: Manually, or after a day, a week
/// or a month without being looked at. Closed tabs go to Recently Closed, so none is lost.
enum TabAutoClose {
    static let choices: [(tag: String, title: String)] = [
        ("manually", "Manually"), ("day", "After one day"), ("week", "After one week"), ("month", "After one month"),
    ]

    /// How long a tab can go unseen before it's closed; nil when tabs are closed by hand.
    static func after(_ choice: String) -> TimeInterval? {
        switch choice {
        case "day": 86_400
        case "week": 7 * 86_400
        case "month": 30 * 86_400
        default: nil
        }
    }
}
