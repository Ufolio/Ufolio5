import AppKit

extension BrokenSiteReport {
    /// VoiceOver hears that it worked, as the scene can't say so.
    @MainActor static func announceOpened() {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: "Report opened in your browser",
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
