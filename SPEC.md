# What Dictio does

Dictio is an English dictionary and thesaurus for iPhone, iPad and Android. The whole dictionary ships inside the app. There is no server, no account and no setup.

## Search

- The app opens with the cursor in the search field.
- Results update with each letter. The word as typed comes first, then words that start with it, most common first. Each result shows its meaning. The first is set larger and shows it in full.
- Capitals, accents, apostrophes and hyphens do not matter for finding a word. They decide the order when several words differ only by them, as *polish* and *Polish* do.
- The first match includes a pronunciation when the meanings share one. Its highlighter saves or removes the word without leaving search.
- Pressing Search opens the best match for the current query once. Editing or clearing the query, leaving search or choosing a result cancels a pending submission.
- When nothing starts with the query, close spellings are offered and labelled as guesses.
- `?` stands for one letter and `*` for any number.
- A word or phrase that is mostly crude or offensive can be found, but is not suggested early, and is never listed as a related word of one that is not.

## Entries

- Words with separate origins, such as *bank* and *bank*, are numbered separately.
- Each part of speech shows up to four meanings. The rest are one tap away. Obsolete, rare, dialectal, slang and offensive meanings come after everyday ones and carry their label.
- A word that is only a form of another opens that word and says so: *went* opens *go*, and *recieve* opens *receive*.
- A page names the words that look the same but for capitals or accents: *polish* and *Polish*.
- Tapping a word in a definition or example shows its meaning beneath the passage. A second tap dismisses it. Tapping another word replaces it.
- The chevron collapses or expands the definition. Tapping its headword opens the full entry. Back returns to the same passage with the preview in place.
- Related words appear under the meaning they belong to. The Thesaurus section adds synonym sets, each with its own description.
- An entry also shows pronunciation, origin, and the nearest common words in the alphabet. The phone's own voice can say the word, unless its pronunciation depends on the meaning.
- Each entry links to its Wiktionary page, which is also where to correct a mistake.

## Saved and recent words

- Saving a word highlights it wherever it appears.
- Recent shows the last 200 entries opened. Clear appears beside the list when it has words and asks for confirmation. It preserves Saved and the history preference. About Dictio → Privacy & history lets the reader pause recording without erasing past visits. Typed text and inline previews are never recorded.
- Saved words can be exported as a CSV file, which names the source of each meaning.
- Both lists are stored only on the device. Saved words are part of the device backup, which the owner controls. Recent words are excluded from it.

## From other apps

- iOS: *Define with Dictio* in the share sheet of selected text.
- Android: *Dictio* in the menu for selected text, and in the share sheet.
- The definition appears on top of the other app, and closing it returns there.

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

These need to be measured on those phones before release. `core/examples/try.rs` times the engine alone.
