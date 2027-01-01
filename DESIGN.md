# Design

The page is black ink on plain system background, and one colour: marker yellow.

**Yellow means "yours".** Saving a word draws a highlighter across it, the way people mark up a paper dictionary. The word keeps that mark in search results, in lists and on its page. Nothing else in the app is yellow.

**Headwords are set in Atkinson Hyperlegible Next ExtraBold.** The Braille Institute drew it to keep similar letters apart (I, l and 1, or rn and m), and a headword is where people check a spelling letter by letter. Everything else uses the system face, so it follows the reader's own text settings.

**The first result is the answer.** Give the headword room above the part of speech, pronunciation and full first definition. The highlighter beside it saves the word without moving the cursor. Keep the other matches compact. Allow a second line for longer meanings and more room at large text sizes. Mark the leading spelling suggestion as a question. Keep the typed text editable.

**Platform controls stay standard.** Navigation, search fields, toolbars, menus and sheets are the system's own. The identity is in the words.

Keep list actions beside the list. Show Clear when Recent has words. Saved always offers import and enables export when it has words. Offer Undo briefly after removing a saved word. Leave the keyboard ready on first launch. Show two tappable pattern examples on first launch and again when a search comes up empty. Keep history and backup details under Privacy & history in About Dictio.

| Token | Light | Dark |
| --- | --- | --- |
| Marker | `#FFD60A` | `#FFD60A` |
| Text on marker | `#000000` | `#000000` |
| Quiet text: labels, examples, origins | 6.7:1 grey | 10:1 grey on iOS, 8.6:1 on Android |
| Background, text, separators, selection | system | system |

- Buttons are drawn in ink. A saved word reverses the highlighter button to keep its state visible as the word scrolls away. Actions in a page, such as "6 more meanings", are set apart by weight.
- Meanings are numbered in a fixed left gutter. Sub-meanings are lettered.
- A usage label such as "slang" sits in front of its meaning, in quiet italics. Examples are quiet italics with a fine rule to the left.
- Related words follow “Similar” or “Opposite”. Separate phrases with a small dot so readers can tell “at ease” from “at peace”. Keep each phrase a separate button and wrap the count with the final word when it fits.
- Underline only the word the reader tapped. Its short definition sits below the passage on a neutral background. The chevron folds it down to the headword. The headword opens the full entry.
- In a narrow window, keep search just above the keyboard. In an entry the bottom bar starts a new search, jumps to a section or saves the word. Speech and sharing stay at the top.
- Open a search result directly. Keep native Back gestures between passages. When Reduce Motion is on, the marker appears at once.

## Wide windows

On an iPad or an unfolded phone, the word list stays beside the entry. Use compact rows in the sidebar. Preview the first match in the reading pane until the reader chooses a word. Picking from the list replaces the entry. Opening a preview's headword or a related word adds a page on top, so Back returns to the passage. The width of the window decides this, never the device, and rotating or folding keeps the reader's place.
