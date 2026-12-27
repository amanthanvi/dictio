# Design

The page is black ink on plain system background, and one colour: marker yellow.

**Yellow means "yours".** Saving a word draws a highlighter across it, the way people mark up a paper dictionary. The word keeps that mark in search results, in lists and on its page. Nothing else in the app is yellow.

**Headwords are set in Atkinson Hyperlegible Next ExtraBold.** The Braille Institute drew it to keep similar letters apart (I, l and 1, or rn and m), and a headword is where people check a spelling letter by letter. Everything else uses the system face, so it follows the reader's own text settings.

**The first result is the answer.** Give the headword room above the part of speech, pronunciation and full first definition. The highlighter beside it saves the word without moving the cursor. Keep the other matches compact, each with a line of its meaning. Spelling guesses all have equal weight.

**Platform controls stay standard.** Navigation, search fields, toolbars, menus and sheets are the system's own. The identity is in the words.

Keep list actions beside the list. Recent has Clear and Saved has Export. Hide an action when its list is empty. On first launch, the two wildcard examples run real searches and leave the cursor ready to edit. Keep storage and backup details under Privacy & history in About Dictio.

| Token | Light | Dark |
| --- | --- | --- |
| Marker | `#FFD60A` | `#FFD60A` |
| Text on marker | `#000000` | `#000000` |
| Quiet text: labels, examples, origins | 6.7:1 grey | 8.6:1 grey |
| Background, text, separators, selection | system | system |

- Buttons are drawn in ink. Actions in a page, such as "6 more meanings", are set apart by weight.
- Meanings are numbered in a fixed left gutter. Sub-meanings are lettered.
- A usage label such as "slang" sits in front of its meaning, in quiet italics. Examples are quiet italics on their own line.
- Related words are semibold, on the same line as their heading, "Similar" or "Opposite".
- Underline only the word the reader tapped. Its short definition sits below the passage on a neutral background. The chevron folds it down to the headword. The headword opens the full entry.
- Motion: the marker stroke when saving takes 250 ms. With Reduce Motion on, it appears at once. Everything else is the system's own transition.

## Wide windows

On an iPad or an unfolded phone, the word list stays beside the entry. Picking from the list replaces the entry. Opening a preview's headword or a related word adds a page on top, so Back returns to the passage. The width of the window decides this, never the device, and rotating or folding keeps the reader's place.
