# What Dictio does

Dictio is an English dictionary and thesaurus for iPhone, iPad and Android. The whole dictionary ships inside the app. There is no server, no account and no setup.

## Search

- The app opens with the cursor in the search field.
- Results update with each letter. The word as typed comes first, then words that start with it, most common first. Each result shows its meaning. On a phone the first match shows its opening meaning in full. In a wide window the list stays compact and the first match appears alongside it until the reader chooses an entry.
- Capitals, accents, apostrophes and hyphens do not matter for finding a word. They decide the order when several words differ only by them, as *polish* and *Polish* do. A spelling that opens on its own meaning is listed too, so *resume* also offers *résumé*.
- The first match includes a pronunciation when the meanings share one. Its highlighter saves or removes the word without leaving search.
- Pressing Search opens the best match for the current query once. Editing or clearing the query, leaving search or choosing a result cancels a pending submission.
- Each preview labels its opening meaning. For a clear inflection, the relationship appears above the base meaning. Ambiguous forms can list alternatives.
- A spelling suggestion may lead when there is no literal match or only rare completions. It is marked as a question. Exact entries and familiar completions retain priority.
- Long-press a result for save and copy. Tap a pattern example on the first screen or after an unsuccessful search to edit it.
- `?` stands for one letter and `*` for any number.
- A word or phrase that is mostly crude or offensive can be found, but is not suggested early, and is never listed as a related word of one that is not.

## Entries

- Back returns to the previous passage or the original results. New search clears the field and puts the cursor back in it.
- Jump to section goes to the top, a part of speech, an origin, the Thesaurus or nearby words when present. Section links keep working after more meanings are shown.
- Words with separate origins, such as *bank* and *bank*, are numbered separately.
- Each part of speech shows up to four meanings. The rest are one tap away. Prefer present-day senses. Keep register, region and usage warnings with their senses.
- A word that is only a form of another opens that word and says so: *went* opens *go*, and *recieve* opens *receive*.
- See also links similar spellings such as *polish* and *Polish*, and a small set of frequently confused pairs such as *affect* and *effect*.
- Tapping a word in a definition or example shows its meaning beneath the passage. A second tap dismisses it. Tapping another word replaces it.
- The chevron collapses or expands the definition. Tapping its headword opens the full entry. Back returns to the same passage with the preview in place.
- Related words appear under the meaning they belong to. The Thesaurus section adds synonym sets, each with its own description.
- An entry also shows pronunciation, origin, and the nearest common words in the alphabet. The phone's own voice can say the word, unless its pronunciation depends on the meaning.
- Each entry links to its Wiktionary page, which is also where to correct a mistake.

## Saved and recent words

- Saving a word highlights it wherever it appears.
- When a spelling points to one specific meaning, Saved and Recent keep that spelling. Reopening *résumé* returns to the employment noun. *Resume* still opens on the verb. The two are saved separately. The heading of a page opened as *résumé* shows whether *résumé* is saved, even though it reads *resume*. Ordinary forms such as *went* keep the base word *go* when saved or recorded from the full entry.
- Recent shows the last 200 entries opened. Clear appears beside the list when it has words and asks for confirmation. It preserves Saved and the history preference. About Dictio → Privacy & history lets the reader pause recording without erasing past visits. Typed text, automatic wide-screen previews and inline definitions stay out of Recent.
- From Saved, import a UTF-8 text file with one word or phrase per line, or a Dictio CSV. Imports append unseen words, keep case distinctions and retain entries unavailable in the current edition. The report counts additions, duplicates and unavailable words. A single import accepts up to 50,000 entries, 512 UTF-16 units per word and 16 MiB.
- Export includes the word, part of speech or relationship, opening meaning and source. Removing from Saved offers Undo. A failed write must be reported, and unreadable data must be preserved.
- Both lists are stored only on the device. Saved words are part of the device backup, which the owner controls. Recent words are excluded from it.

## From other apps

- iOS: *Define with Dictio* in the share sheet of selected text.
- Android: *Dictio* in the menu for selected text, and in the share sheet.
- The definition appears on top of the other app. Closing it returns there. An unmatched short selection can offer nearby spellings or individual words. Only deliberately opened entries enter history.
- On iOS the **Define a word** Shortcuts action returns the exact entry’s preview without changing history. With a hardware keyboard, use Command-F for search and Command-S on an open entry to toggle its highlight. Android supports Control-F, Control-S and Escape.

## Privacy

- The app contains no networking code. On Android it does not hold the internet permission, and the build removes that permission if a library adds it.
- Links open in the browser, and only when tapped.

## Performance targets

At the 95th percentile, on an iPhone 13 and a Galaxy A16 5G:

| From | To | Target |
| --- | --- | --- |
| Tapping the icon | The search field accepts typing | 1 s |
| A keystroke | Its results are visible | 50 ms |
| Tapping a result | The definition is readable | 100 ms |

Measure on those phones before release, including a fresh airplane-mode launch, a 10,000-word library, rapid typing followed by Return, and a broad wildcard followed by a normal prefix. Check idle CPU and extension memory separately. `core/examples/try.rs` times the engine alone.

For a repeatable check of iOS reading performance, run
`ReadingPerformanceTests/testFirstLayout` in Xcode with optimizations enabled.
Each sample lays out four freshly opened entries (`serene`, `run`, `bank`, and
`take`) using the bundled dictionary. Compare samples on the same device, at
the same font size, with the same dictionary edition. The measurement starts
with decoded pages and ends after layout. It excludes navigation and display
time, so the tap-to-readable target still needs an end-to-end check.
