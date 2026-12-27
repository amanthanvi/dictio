import SwiftUI

/// Stable identity for one gloss or example in an entry, so an occurrence
/// belongs to its sentence even when identical text appears elsewhere.
struct ProseID: Hashable {
    let sense: String
    /// `-1` for the meaning itself; `0...` for its examples.
    let example: Int
}

/// One preview per entry.
struct InlineDefinition: Equatable {
    let source: ProseID
    let index: Int
    let hit: Hit
    var collapsed = false
}

struct DefinitionText: View, Equatable {
    let id: ProseID
    let pageWord: String
    let label: String
    let text: String
    let example: Bool
    /// Only non-nil for the single sentence that owns the open preview.
    let activePreview: InlineDefinition?
    let onTap: (_ source: ProseID, _ text: String, _ start: Bool, _ index: Int) -> Void
    let onToggleCollapse: () -> Void
    let onDismiss: () -> Void
    let onOpen: (String) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.pageWord == rhs.pageWord
            && lhs.label == rhs.label
            && lhs.text == rhs.text
            && lhs.example == rhs.example
            && lhs.activePreview == rhs.activePreview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WordText(label: label, text: text, faint: example, selected: activePreview?.index) { word, start, index in
                onTap(id, word, start, index)
            }
            .font(example ? .callout : .body)
            .italic(example)
            .fixedSize(horizontal: false, vertical: true)
            if let activePreview {
                InlineTray(
                    item: activePreview,
                    onOpen: { onOpen(activePreview.hit.word) },
                    onToggleCollapse: onToggleCollapse,
                    onDismiss: onDismiss
                )
                .id(id)
            }
        }
    }
}

private struct InlineTray: View {
    @Environment(Library.self) private var library
    let item: InlineDefinition
    let onOpen: () -> Void
    let onToggleCollapse: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        let hit = item.hit
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button(action: onOpen) {
                    HStack(spacing: 6) {
                        Headword(word: hit.word, size: 21, style: .title3, saved: library.isSaved(hit.word))
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .accessibilityLabel("Open \(hit.word)")
                Button(action: onToggleCollapse) {
                    Image(systemName: item.collapsed ? "chevron.down" : "chevron.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel(item.collapsed ? "Expand definition" : "Collapse definition")
                .accessibilityAction(named: "Dismiss definition", onDismiss)
            }
            if !item.collapsed {
                Text(hit.gloss)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 8)
                    .padding(.bottom, 12)
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
    }
}
