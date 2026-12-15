# KURA-04G navigation evidence

## Legacy inventory

Reviewed [voelgoed_bookkart at 987054b](https://github.com/Carpe-Diem-Media/voelgoed_bookkart/tree/987054b7f8a960a017dfad84f9e27180133fd409). The builder, README and validator under `tools/bible_toc` describe a book-level NCX and separate navigation and reference JSON. The builder merges repeated chapter markers and supplies chapter 1 for single-chapter books. Kura consumes only verified output.

- `lib/screens/bible/bible_navigation_screen.dart` expands books and chapters and offers direct chapter opening and individual verse selection. It accepts keyboard submission and a search button. The legacy screen loads extra aliases on demand. Both v0.3 alias sets agree.
- `lib/utils/bible_reference_parser.dart` accepts case-insensitive book names, multiword aliases, a chapter and an optional colon and verse. Kura preserves the grammar and rejects an explicit missing verse. Legacy lookup could silently open the chapter.
- `lib/services/bible_reader_coordinator.dart` requires a local download, prevents overlapping sessions and checks session and action identities. The Android reader reopens at the chosen target or falls back on cancellation to the current, captured or saved locator. Ordinary opening restores the saved place. The legacy non-Android path opens normally without exact-target guarantees.
- Kura keeps the same live reader behind the sheet. Selecting a destination invokes Readium after the session guard passes. Dismissal sends no command. The existing session owns interruption, locator events and persistence by enrollment and file identity. A new digest or file version has a different position key.

P-13 remains open. The legacy product page also offers a selector before opening the reader. Kura offers it inside the reader. Owner review should cover that entry point, continuity of legacy saved places and any required bookmark, note or highlight migration. This slice neither imports legacy state nor establishes iOS parity.

## Edition verification

Die nuwe Nuwe Testament, Afrikaans EPUB 2.0, OPF identifier `nnt-bible`, 537,978 bytes. SHA-256 is `c062350926a724c9096e3356c349de2757e8fd45428936349fb9559ab4b0c39c`. Both legacy v0.3 assets match the reference commit. The legacy strict validator passed. The [generator](../../app/tool/nnt_index.py) independently compared the OPF spine, every XHTML ID in order, navigation hrefs, alias sets and all reference records.

All 27 books, 260 chapters and 7,815 verse destinations matched. No missing, duplicate, extra or invalid destinations were found. Numbering is sparse. For example, Joh 3:14 has no anchor. The edition contains 14 verse-zero anchors, which remain selectable only where present. No missing numbers were inferred or filled.

The [generated inventory](../../app/lib/nnt_index.dart) records each book slug, all 104 names and aliases, and exact verse numbers by chapter in source order. The generator checks that chapters are consecutive starting at 1. The path is `OEBPS/Text/<slug>.xhtml`. Chapter IDs are `<slug>-<chapter>`, with `-<verse>` appended for verses. The legacy hrefs are relative to the OPF in `OEBPS/`.

| Input | Verified Readium destination |
| --- | --- |
| Joh 3:16 | `OEBPS/Text/johannes.xhtml#johannes-3-16` |
| Handelinge 2:1 | `OEBPS/Text/handelinge.xhtml#handelinge-2-1` |
| 1 Kor 13 | `OEBPS/Text/1-korintiers.xhtml#1-korintiers-13` |
| Openbaring 21:4 | `OEBPS/Text/openbaring.xhtml#openbaring-21-4` |

The app binds the compiled metadata to the verified local file ID, version 1 (the lab version) and exact digest. No production file ID or release version was supplied. Other versions require explicit verification before enabling this index. Runtime lookup uses only the current Readium spine and local metadata. The signed library response does not grow. No private EPUB, previews or position records belong in Git.

## Android verification

Samsung Galaxy Note10 Lite (SM-N770F), Android 13, standalone debug lab, private profile 2. Airplane mode was enabled and Wi-Fi disabled. Opened the verified EPUB, entered each of the four queries above and compared on-screen OCR locally with the target XHTML section. For the chapter query, the opening verse was visible. For the verse queries, the requested verse was visible. Cancelling the selector left the Joh 3:16 reading area pixel-identical. After force-stop, relaunch and reopening the same profile, Joh 3:16 remained visible with different page boundaries. This verifies the shared reader on the actual edition. It does not exercise a production entitlement or a signed production download.

Physical iOS was unavailable. No iOS result or P-13 sign-off is claimed. The screenshots show only the navigation sheet.

![Afrikaans chapter and verse selection](selection.png)
![Missing verse feedback](invalid.png)
