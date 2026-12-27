import SwiftUI

/// One preview per entry. An occurrence belongs to its sentence, even when
/// identical text appears in more than one meaning.
struct InlineDefinition: Equatable {
    let source: Namespace.ID
    let index: Int
    let hit: Hit
    var collapsed = false
}

struct DefinitionText: View {
    let label: String
    let text: String
    let example: Bool
    @Binding var preview: InlineDefinition?
    let resolve: (String, Bool) -> String?
    let open: (String) -> Void

    @Namespace private var source
    @Environment(Library.self) private var library

    private var current: InlineDefinition? { preview?.source == source ? preview : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WordText(label: label, text: text, faint: example, selected: current?.index, open: lookUp)
                .font(example ? .callout : .body)
                .italic(example)
            if let current {
                tray(current).id(source)
            }
        }
    }

    private func lookUp(_ text: String, _ start: Bool, _ index: Int) {
        if current?.index == index {
            preview = nil
            return
        }
        // Only fetch the small index record. The full page, including its
        // thesaurus, is decoded only when the reader opens the headword.
        guard let word = resolve(text, start), let hit = Lexicon.shared.rows([word]).first else { return }
        preview = InlineDefinition(source: source, index: index, hit: hit)
        AccessibilityNotification.Announcement("\(hit.word). \(hit.gloss)").post()
    }

    private func tray(_ item: InlineDefinition) -> some View {
        let hit = item.hit
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button { open(hit.word) } label: {
                    HStack(spacing: 6) {
                        Headword(word: hit.word, size: 21, style: .title3, saved: library.isSaved(hit.word))
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .accessibilityLabel("Open \(hit.word)")
                Button { preview?.collapsed.toggle() } label: {
                    Image(systemName: item.collapsed ? "chevron.down" : "chevron.up")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .accessibilityLabel(item.collapsed ? "Expand definition" : "Collapse definition")
                .accessibilityAction(named: "Dismiss definition") { preview = nil }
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
