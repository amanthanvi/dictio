import CoreText
import Observation
import SwiftUI

/// Stable identity for one gloss or example in an entry, so an occurrence
/// belongs to its sentence even when identical text appears elsewhere.
struct ProseID: Hashable {
    /// Pre-order sense index within the entry's `EntryPlan`.
    let sense: Int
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

/// Per-sentence observation target so opening, switching, collapsing, or
/// dismissing a preview only updates the affected sentence.
@MainActor @Observable
final class ProseSlot {
    /// Tracked separately so collapsing or expanding a tray does not touch `WordText`.
    var selectedIndex: Int?
    var item: InlineDefinition?

    init(item: InlineDefinition? = nil) {
        self.selectedIndex = item?.index
        self.item = item
    }
}

/// Owns the single inline preview for one entry page without invalidating
/// `EntryView` or unrelated rows in its `LazyVStack`.
@MainActor @Observable
final class PreviewStore {
    struct Reveal: Equatable {
        let id: ProseID
        let token: Int
    }

    @ObservationIgnored private(set) var current: InlineDefinition?
    @ObservationIgnored private(set) var visibleSource: ProseID?
    @ObservationIgnored private var slots: [ProseID: WeakSlot] = [:]
    @ObservationIgnored private var nextToken = 0
    /// Updated only when a preview is shown or expanded from collapsed.
    private(set) var reveal: Reveal?

    private struct WeakSlot {
        weak var value: ProseSlot?
    }

    func visibilityChanged(for source: ProseID, visible: Bool) {
        guard source == current?.source else { return }
        visibleSource = visible ? source : nil
    }

    func slot(for id: ProseID) -> ProseSlot {
        if let existing = slots[id]?.value {
            return existing
        }
        if slots.count > 64 {
            slots = slots.filter { $0.value.value != nil }
        }
        let created = ProseSlot(item: current?.source == id ? current : nil)
        slots[id] = WeakSlot(value: created)
        return created
    }

    func show(_ next: InlineDefinition) {
        let previous = current
        if previous?.source != next.source { visibleSource = nil }
        current = next
        if let previousID = previous?.source, previousID != next.source {
            if let oldSlot = slots[previousID]?.value {
                oldSlot.selectedIndex = nil
                oldSlot.item = nil
            }
        }
        if let newSlot = slots[next.source]?.value {
            if newSlot.selectedIndex != next.index {
                newSlot.selectedIndex = next.index
            }
            newSlot.item = next
        }
        if !next.collapsed {
            bumpReveal(for: next.source)
        }
    }

    func toggleCollapse() {
        guard var item = current else { return }
        item.collapsed.toggle()
        current = item
        slots[item.source]?.value?.item = item
        if !item.collapsed {
            bumpReveal(for: item.source)
        }
    }

    func clear() {
        guard let previousID = current?.source else { return }
        current = nil
        visibleSource = nil
        if let oldSlot = slots[previousID]?.value {
            oldSlot.selectedIndex = nil
            oldSlot.item = nil
        }
    }

    func clearIfOwned(by senseIDs: Set<Int>) {
        guard let current, senseIDs.contains(current.source.sense) else { return }
        clear()
    }

    private func bumpReveal(for id: ProseID) {
        nextToken &+= 1
        reveal = Reveal(id: id, token: nextToken)
    }
}

struct DefinitionText: View, Equatable {
    @Environment(\.fontResolutionContext) private var fontContext
    let id: ProseID
    let label: String
    let text: String
    let example: Bool
    let copyActions: [ProseCopyAction]
    let slot: ProseSlot
    let preview: PreviewStore
    let onTap: (_ source: ProseID, _ text: String, _ start: Bool, _ index: Int) -> Void
    let onOpen: (String) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
            && lhs.label == rhs.label
            && lhs.text == rhs.text
            && lhs.example == rhs.example
            && lhs.copyActions == rhs.copyActions
            && lhs.slot === rhs.slot
            && lhs.preview === rhs.preview
    }

    var body: some View {
        let font = (example ? Font.callout.italic() : .body).resolve(in: fontContext).ctFont
        let baseline = ceil(CTFontGetAscent(font))
        VStack(alignment: .leading, spacing: 8) {
            WordText(
                label: label, text: text, faint: example, selected: slot.selectedIndex,
                font: font, copyActions: copyActions
            ) { word, start, index in
                onTap(id, word, start, index)
            }
            .alignmentGuide(.firstTextBaseline) { _ in baseline }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, example ? 10 : 0)
            .overlay(alignment: .leading) {
                if example { Rectangle().fill(Color(.separator)).frame(width: 2) }
            }
            InlineTraySlot(id: id, slot: slot, preview: preview, onOpen: onOpen)
        }
    }
}

private struct InlineTraySlot: View {
    let id: ProseID
    let slot: ProseSlot
    let preview: PreviewStore
    let onOpen: (String) -> Void

    var body: some View {
        if let activePreview = slot.item {
            InlineTray(
                item: activePreview,
                onOpen: { onOpen(activePreview.hit.word) },
                onToggleCollapse: { preview.toggleCollapse() },
                onDismiss: { preview.clear() }
            )
            .id(id)
            .onScrollVisibilityChange(threshold: 0.2) { visible in
                preview.visibilityChanged(for: id, visible: visible)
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
                if !hit.pos.isEmpty {
                    Text(hit.pos).font(.footnote.weight(.medium))
                        .foregroundStyle(Color.quiet).padding(.bottom, 4)
                }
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
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .contain)
    }
}
