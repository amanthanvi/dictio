import SwiftUI
import UIKit

/// One contextual copy action exposed via long-press menus and VoiceOver custom actions.
struct ProseCopyAction: Equatable, Sendable {
    let title: String
    let text: String
    let announcement: String
}

private struct ProseCopyActionsKey: EnvironmentKey {
    static let defaultValue: [ProseCopyAction] = []
}

extension EnvironmentValues {
    var proseCopyActions: [ProseCopyAction] {
        get { self[ProseCopyActionsKey.self] }
        set { self[ProseCopyActionsKey.self] = newValue }
    }
}

/// Formats accessible contextual copy choices for IPA pronunciations.
enum PronunciationCopy {
    static func actions(for ipa: [Pronunciation]) -> [ProseCopyAction] {
        guard !ipa.isEmpty else { return [] }
        if ipa.count == 1 {
            return [
                ProseCopyAction(
                    title: "Copy pronunciation",
                    text: ipa[0].text,
                    announcement: "Copied pronunciation"
                ),
            ]
        }
        let all = ipa.map { $0.region.isEmpty ? $0.text : "\($0.region) \($0.text)" }.joined(separator: ", ")
        var items = [
            ProseCopyAction(
                title: "Copy pronunciation",
                text: all,
                announcement: "Copied pronunciation"
            ),
        ]
        var seenRegions = Set<String>()
        for entry in ipa where !entry.region.isEmpty && seenRegions.insert(entry.region).inserted {
            items.append(
                ProseCopyAction(
                    title: "Copy \(entry.region) pronunciation",
                    text: entry.text,
                    announcement: "Copied \(entry.region) pronunciation"
                )
            )
        }
        return items
    }
}

@MainActor
enum CopySupport {
    /// Overridable in tests so copy actions can be verified without touching the system pasteboard.
    static var sink: ((_ text: String, _ announcement: String?) -> Void)?

    static func copy(_ text: String, announcement: String? = nil) {
        guard !text.isEmpty else { return }
        if let sink {
            sink(text, announcement)
            return
        }
        UIPasteboard.general.string = text
        if let announcement {
            AccessibilityNotification.Announcement(announcement).post()
        }
    }
}
