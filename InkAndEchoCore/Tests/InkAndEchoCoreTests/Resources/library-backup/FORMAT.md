# Echoleaf library backup format, version 1

Brief 41. Written by the coordinator (a41). Both halves, Swift (`b41`) and Dart (`c41`), implement exactly this and test against the fixtures beside it. The code wins over this file only where it is a fact about existing behaviour. Where this file says "as today", the existing code is the definition.

Canonical copy: `InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/library-backup/FORMAT.md` (tracked, next to the fixtures). `.claude/brief41/shared/library-backup-format.md` is a pointer to it.

## 1. Facts found in the code (they shaped this format)

1. **No stored fingerprint exists on either platform.** `Book` (SwiftData V3) and `StoredBook` (Dart) hold no hash. What exists, both computed on demand and proven identical across platforms by shared fixtures:
   - `book.wordListSha256`: `SyncBackup.wordListSHA256(segments)` and Dart `bookWordListSha256(segments)`. SHA-256 over, for each segment, two length-prefixed frames: the segment id, then the tokenized words joined by one space. It identifies the parsed text, not the file.
   - `audio.sha256`: SHA-256 of the audio file bytes (of the original file when the app converted or stitched it; `partsSha256` for stitched parts), as the sync backup stores it today.
   This format does not add a model field. The fingerprint is computed when needed (section 4).
2. **There is no library name and there are no collections or folders** on any platform. `libraryName` and `collections` exist in the manifest as optional, ignored-but-kept fields. Writers omit them today. The default file name uses "Echoleaf Library".
3. **Annotations have no edit time.** `SharedAnnotation` (the portable item inside the sync file) has `createdAt` only. The merge rule "newer edit wins" needs one. This format adds an optional `updatedAt` to the annotation items it carries in `state.json` (not inside the per-book sync file, which stays as today). Each half must record `updatedAt` when a note or colour is edited (an optional model field with a nil default on both platforms). Without it on either side, see merge rule M2.
4. **Settings are stored differently per platform even under the same key.** Swift writes `UserDefaults` (`@AppStorage`), Dart writes `SharedPreferences`. Most keys share the `inkandecho.*` name, but some values differ: `inkandecho.theme` is `readingTheme|light|dark|matchDevice` on Apple and `reading|light|dark|system` on Flutter; `inkandecho.reader.twoPages` is `Auto|Always|Never` on Apple and `auto|always|never` on Flutter; Apple stores `inkandecho.paginated` (inverse) where Flutter stores `inkandecho.reader.scroll`; font `newYork` exists on Apple only. The settings layer below therefore has canonical keys and values with a mapping per platform.
5. **A book may have no audio and no alignment.** The per-book sync file requires audio and an alignment. So every book carries a `state.json` (annotations, place), and the sync file is present only when the book has audio plus an alignment.

## 2. Archive

A ZIP file named `<Library name or "Echoleaf Library"> <YYYY-MM-DD>.echoleaf-backup` (name made safe as `SyncBackup.fileStem` does today). Entries use `/` separators and no leading slash. JSON entries are Deflate, media and ebook entries are Stored. Writers must support entries over 4 GiB (zip64) when the backup holds files.

```
manifest.json
settings.json                        (only when settingsIncluded)
library/<key>/state.json             every book
library/<key>/sync.inkecho-sync.json only when the book has audio and an alignment (as today, unchanged)
library/<key>/cover.<ext>            optional (jpg|png)
files/<key>/book.<ext>               contents "data+files" only (epub|mobi|pdf)
files/<key>/audio.<ext>              contents "data+files" only, one or more (audio-1.<ext>, audio-2.<ext> ... when more than one)
```

`<key>` is chosen by the writer, matches `^[a-z0-9][a-z0-9-]{0,63}$`, and is unique in the archive. It is a path component only. Readers never use it as an identity (identity is the fingerprint, section 4). Writers should use the book's local id lowercased.

Any other entry name is ignored but allowed (kept data, never an error).

Dates everywhere: ISO 8601 UTC with milliseconds, `2026-12-12T10:00:00.000Z` (`WireDate` on Swift, `iso8601UtcMillis` on Dart).

## 3. manifest.json

```json
{
  "format": "echoleaf-library-backup",
  "formatVersion": 1,
  "createdAt": "2026-12-12T10:00:00.000Z",
  "app": { "platform": "ios", "version": "0.9.0" },
  "libraryName": null,
  "contents": "data",
  "settingsIncluded": true,
  "sizes": { "dataBytes": 123456, "filesBytes": 0 },
  "books": [ { ...book entry... } ],
  "collections": []
}
```

- `format` must equal `echoleaf-library-backup`, else "This is not an Echoleaf backup."
- `formatVersion`: integer. A reader supports versions up to its own. A larger one is refused with the exact text **"This backup was made by a newer Echoleaf. Update the app to restore it."** A version below 1 or a non-integer is a malformed file.
- `app.platform`: `ios|macos|android|linux|windows` (the same set as `SyncBackup.Platform`). Unknown platform strings are accepted and kept.
- `contents`: `"data"` or `"data+files"`.
- `sizes`: writer's estimate of the two parts, used by the "Library data plus book and audio files" size preview. Informational for readers.
- Unknown keys at any level are ignored, never an error.

### Book entry

```json
{
  "key": "5b1c7e0a-...",
  "title": "Fixture One",
  "author": "Test Author",
  "addedAt": "2026-12-01T09:00:00.000Z",
  "lastReadAt": "2026-12-07T13:15:00.123Z",
  "fingerprint": {
    "wordListSha256": "bc1dce8d...",
    "ebookFileSha256": "...64 hex..."
  },
  "ebook": { "extension": "epub" },
  "audio": {
    "sha256": "...64 hex...",
    "durationSeconds": 3.5,
    "originalFileName": "Fixture.m4b",
    "partsSha256": null,
    "extension": "m4b"
  },
  "hasSync": true,
  "cover": { "path": "library/5b1c.../cover.jpg" },
  "files": {
    "ebook": { "path": "files/5b1c.../book.epub", "bytes": 1234, "sha256": "..." },
    "audio": [ { "path": "files/5b1c.../audio.m4b", "bytes": 5678, "sha256": "..." } ]
  }
}
```

- `fingerprint.wordListSha256` is required. `ebookFileSha256` is optional and strongly recommended: SHA-256 of the stored ebook file bytes (`book.<ext>`).
- `audio` is null when the book has no audio. When present, `audio.sha256` and `partsSha256` follow the existing sync file rule exactly (the original digest when the app converted or stitched the audio, `partsSha256` only for 2+ parts). They are what `SyncBackup.restore` verifies. When `hasSync` is true they must equal the same fields inside `sync.inkecho-sync.json`.
- `hasSync` says whether `library/<key>/sync.inkecho-sync.json` exists.
- `cover` omitted when none.
- `files` is present only when `contents` is `data+files`. `files.ebook` and `files.audio` may each be absent (a book without audio has no `audio` list). `files.audio[*].sha256` is the digest of the file as stored in the archive, which for a converted or stitched audiobook differs from `audio.sha256` (restore reconstructs the converted-source sidecar from `state.json`, section 5).
- Unknown keys are ignored and kept.

## 4. Fingerprint and matching

Two books are the same book when either holds:

1. both have `ebookFileSha256` and they are equal; or
2. `wordListSha256` is equal.

Compute order, because parsing is the expensive part (Swift re-parses the stored file; Dart reads stored segments):

- Backup side: write both. Hash the stored ebook file by streaming (never loading it whole). `wordListSha256` comes from the parsed segments the app already uses.
- Restore summary ("already here"): for each backup book, first compare `ebookFileSha256` against the streamed hash of each local ebook file. Only a local book whose normalized title and author equal the backup book's, and whose file hash did not match, gets its `wordListSha256` computed (parse) for the second comparison. Normalized means Unicode case-folded and whitespace-collapsed.
- Import side (pending entries): an import already has the file and its parsed segments, so it computes both hashes for free.

Different parser output on two platforms for the same file (a PDF, a Calibre-converted book) gives different word-list hashes. Matching then falls to the file hash; if neither matches, the book counts as not here. This is the same behaviour the per-book sync backup has today (`matchesBook` false).

The audio check is separate and unchanged: an alignment and transcript apply only when the attached audio's digest verifies against `audio.sha256` (and `partsSha256`) through the existing `SyncBackup.restore` routine.

## 5. library/<key>/state.json

Authoritative for annotations and the place. The copies of annotations and progress inside `sync.inkecho-sync.json` (written by today's exporter) are ignored on a library restore.

```json
{
  "stateVersion": 1,
  "annotations": [
    { "id": "...", "kind": "highlight", "color": "sage", "note": null, "quote": "me",
      "segmentId": "chapter-1", "paragraphIndex": 0, "quoteStart": 5, "quoteEnd": 7,
      "createdAt": "2026-12-06T18:30:00.000Z", "updatedAt": "2026-12-06T18:30:00.000Z" }
  ],
  "place": { "wordIndex": 2, "audioSeconds": null, "percent": 33, "updatedAt": "2026-12-07T13:15:00.123Z" },
  "chapters": { "chapters": [ { "title": "Part 1", "startSeconds": 0 } ], "partsSha256": null },
  "convertedSource": { "sourceSHA256": "...", "convertedSHA256": "..." },
  "audioOriginalName": "Fixture.m4b"
}
```

- `annotations` items are exactly `SharedAnnotation` (as in `annotations-shared.json`; kinds `highlight|bookmark|note`, so page bookmarks are in here) plus the optional `updatedAt`. Decode rules are the existing ones (a damaged item is skipped, the rest restore, the skip is reported).
- `place` is exactly `SyncBackup.Progress`, null when the book was never opened.
- `chapters` is the existing `chapters.json` (`AudiobookChapters`) verbatim, or null. `convertedSource` is the existing converted-source sidecar fields, or null. `audioOriginalName` is the existing original-name sidecar, or null. On a restore with files, these three are written back as the sidecars beside the restored audio so the audio digest check keeps working.
- Unknown keys are ignored and kept.

`library/<key>/sync.inkecho-sync.json` is byte-for-byte what `SyncBackupExporter` / the Dart exporter writes today. Do not change the schema, the AlignmentMap inside it, or its encoding.

## 6. settings.json

```json
{
  "settingsVersion": 1,
  "values": { "reader.theme": "custom", "reader.customColors": "F4EFE6:1F1A14:B05A2A/forked/accent/silk" },
  "platform": { "apple": { "inkandecho.librarySort": "lastRead" }, "flutter": { "inkandecho.pageTurnMode": "slide" } }
}
```

`values` holds canonical keys. `platform.apple` and `platform.flutter` hold raw preference keys exactly as that family stores them (Apple family = iOS, iPadOS, Mac; Flutter family = Android, Windows, Linux). A reader applies a `platform` section only when it belongs to its own family. A write includes only keys the user has explicitly set (a key never written on the device is absent, and restore never fills a default over it).

### Canonical keys

| canonical key | type and values | Apple key and encoding | Flutter key and encoding |
|---|---|---|---|
| `appearance.mode` | `reading` `light` `dark` `system` | `inkandecho.theme`: `readingTheme` `light` `dark` `matchDevice` | `inkandecho.theme`: `reading` `light` `dark` `system` |
| `reader.theme` | `paper` `white` `sepia` `sage` `mist` `blush` `slate` `midnight` `amberNight` `dark` `black` `system` `custom` | `inkandecho.reader.theme` same names | same key, same names |
| `reader.customColors` | string, kept verbatim | `inkandecho.reader.customColors` | same key |
| `reader.font` | `literata` `sourceSerif` `newYork` `atkinson` | `inkandecho.reader.font` same | same key. `newYork` is Apple-only |
| `reader.size` | number 14 to 32 | `inkandecho.reader.size` | same key |
| `reader.lineSpacing` | number | `inkandecho.reader.lineSpacing` | same key |
| `reader.margins` | `narrow` `normal` `wide` | same key and names | same |
| `reader.twoPages` | `auto` `always` `never` | `inkandecho.reader.twoPages`: `Auto` `Always` `Never` | same key, lowercase |
| `reader.justify` `reader.indent` `reader.dropCap` | bool | `inkandecho.reader.justify` `.indent` `.dropCap` | same keys |
| `reader.scroll` | bool | `inkandecho.paginated` is the inverse (`scroll = !paginated`) | `inkandecho.reader.scroll` |
| `readAlong.mode` | `off` `word` `sentence` | `inkandecho.readAlongMode` | same key |
| `alignment.choice` | `normal` `fast` `light` `lightFast` | `inkandecho.alignmentChoice` | same key |
| `playback.rate` | number | `inkandecho.playbackRate` | same key |
| `annotations.defaultColor` | `amber` `sage` `rose` `slate` `plum` | `inkandecho.defaultHighlightColor` | same key |

Apple `ReaderTheme` and Flutter `ReaderTheme` have the same 13 names today. The custom theme string (`PAGE:TEXT[:ACCENT]` plus an optional `/tip/color/finish`) is the same string on both platforms and is stored and restored as one opaque string.

### Platform sections (raw keys, same family only)

- `apple`: `inkandecho.backgroundAudio`, `inkandecho.animationsEnabled`, `inkandecho.showDuoCover`, `inkandecho.librarySort`, `inkandecho.watch.rate`, `inkandecho.watch.sentenceMode`.
- `flutter`: `inkandecho.pageTurnMode`, `inkandecho.swipeToFlipEnabled`.

A half may add keys to its own section as the app grows. Adding a key never bumps `settingsVersion`.

### Never backed up (device or session state)

`inkandecho.hasCompletedOnboarding`, `inkandecho.lastOpenedBookID`, `inkandecho.playingBookID`, `inkandecho.demoBookID`, `inkandecho.didMigratePalimpsest`, `inkandecho.readerControlsHintShown`, `inkandecho.reader.settingsTab`, `inkandecho.watch.selectedDownload`, update-check state, any path, token or URL, and the two backup keys below.

### Keeping what a build does not understand

A reader applies the keys and values it knows. Everything else (an unknown canonical key, an unknown value of a known key such as a font this platform lacks, the other family's `platform` section) is saved verbatim in a local preference `inkandecho.backup.keptSettings` (a JSON string with the same `{values, platform}` shape) and written out again in this device's next backup, with this device's own current values winning. Nothing from `settings.json` is ever dropped.

The custom theme string is treated the same way: if the reader's parser accepts it, it is applied. Otherwise the raw string is kept, the device's own custom theme is left alone, and the string is re-emitted untouched on the next backup. A build that parses the string must write back the original text when the user has not edited the theme, so unknown trailing fields survive a round trip through an older or other-platform build. (This closes the brief 40 note: an older build used to drop the custom theme and its bookmark style on downgrade.)

Two more device keys, never exported: `inkandecho.backup.lastBackupAt` (ISO string, drives "Last backup: ..." under the buttons) and `inkandecho.backup.keptSettings`.

## 7. Restore: merge rules (never deletes)

Nothing that exists only on this device is removed: no book, annotation, place or setting.

**Books**
- B1: a backup book that matches a local book (section 4) merges into it. A backup book that does not match: with files, it is imported (file, optional audio, cover) and then merged as a local book; without files, it becomes a pending entry (section 8).
- B2: a failure in one book never stops the rest. The end summary lists skipped books with the reason.
- B3: SwiftData and file writes are atomic per book (one save per book, files staged and moved into place, the same transactional rule the existing attach and import code uses).

**Annotations (per book, by `id`)**
- M1: an incoming annotation whose id and content are not present locally is added. Content duplicates (same kind, segment, paragraph, offsets, quote) are not added twice, as `AnnotationMerge.plan` does today.
- M2: same `id` on both sides but the fields differ: compare `updatedAt` (use `createdAt` when `updatedAt` is missing). The strictly newer one wins field by field as a whole item. Equal, or both timestamps missing on both sides: keep the local item.
- M3: never delete, never apply a tombstone.

**Place** (per book, following brief 40 C9, `SyncBackupPlace`)
- P1: no local place (book at its start, no saved position): take the backup's place.
- P2: both have a place and they differ: one choice covers the whole restore, "Keep my places here" (default) or "Use the backup's places". The choice is shown only when at least one book differs. It is never asked per book.
- P3: equal places: nothing to do.

**Sync data (alignment, transcript)**
- S1: applied with the book's audio through today's `SyncBackup.restore` rules (audio digest, same-book check, transcript rebuild when the text differs). A book with the matching audio here, or restored from files, gets it at once.
- S2: a book that has no audio attached yet keeps the sync data pending until the matching audio is attached (section 8).

**Settings**
- T1: one switch, "Also restore settings and themes", default on, shown only when `settingsIncluded`. Off means `settings.json` is not read, not even into the kept store.
- T2: on: known keys are applied (the backup wins over this device for keys the backup has; keys absent from the backup are untouched). Unknown or other-family content goes to the kept store (section 6).

## 8. Pending entries

A pending entry holds a backup book whose ebook is not here. It is the book's `library/<key>/` folder copied as is, plus `pending.json`:

```json
{
  "pendingVersion": 1,
  "receivedAt": "2026-12-12T10:05:00.000Z",
  "backupCreatedAt": "2026-12-12T10:00:00.000Z",
  "fingerprint": { "wordListSha256": "...", "ebookFileSha256": "..." },
  "placesChoice": "keepMine",
  "title": "Fixture One",
  "stage": "waitingForEbook"
}
```

- Location: Apple `Application Support/InkAndEcho/PendingBackup/<wordListSha256>/`, Flutter `<app support>/PendingBackup/<wordListSha256>/`. One entry per word-list hash. A second backup with the same hash merges into the entry with the same rules as section 7 (newer `updatedAt`, never delete).
- `placesChoice` is the choice made for the whole restore (`keepMine` or `useBackup`), used when the entry is applied later.
- On every ebook import (any import path, including re-import after removing a book), the import computes both hashes. If a pending entry matches, it applies `state.json` (annotations merge M1 to M3, place P1 to P3 with `placesChoice`), then shows **"Restored from your library backup: <title>"**. `stage` becomes `waitingForAudio` when `hasSync` is true, else the entry is deleted.
- `waitingForAudio`: on every audio attach, if the book has a pending entry with a sync file and the attached audio verifies against `audio.sha256` (existing routine), apply the alignment and transcript and delete the entry. A non-verifying audio leaves the entry alone and says nothing new.
- Under Settings > Backup & Restore, the list reads "Waiting for their files: N books". It shows titles, and "Forget" per book and for all deletes entries (and nothing else).

## 9. Safety rules (both halves)

- **Zip slip:** reject any entry whose name is absolute, contains a `..` component, a backslash, a drive letter, a NUL or control character, or resolves outside the restore folder after normalization. Refuse the whole file with a clear message. Never extract by joining the entry name into a path without the check. Never follow symlinks inside the archive (reject entries marked as symlinks).
- **Limits** (decompressed, enforced while streaming, not from the zip header alone): `manifest.json` 4 MiB, `settings.json` 1 MiB, `state.json` 16 MiB, a sync file 512 MiB, a cover 16 MiB, any ebook 1 GiB, any audio file 16 GiB. At most 5,000 books and 30,000 entries. Stop when streamed bytes exceed the limit or the header's declared size.
- **Duplicate entry names** are refused. Entry names are compared case-sensitively for the path check and case-insensitively for duplicates.
- **Media is streamed** to its destination in bounded chunks and hashed as it goes. Never load an ebook or audio file whole.
- **Malformed file** (not a zip, no manifest, bad JSON, wrong `format`, missing required field) is one clear error ("This is not a valid Echoleaf backup."), never a crash, never a partial restore. A file whose book entries individually fail leaves those books skipped and the rest restored.
- **Backup writing:** write to a staging file in the same directory as the destination (or the system temp for a share sheet) and rename into place only when complete. Cancel and failure delete the staging file. The final file exists only if it is whole.
- **Disk space:** with files, refuse before writing when the destination's free space is below `sizes.dataBytes + sizes.filesBytes` plus 5 percent plus 64 MiB, with a message naming the missing amount. On restore, refuse the files step when the free space cannot hold the missing files.
- **Swift 6:** a closure handed to a system framework (file coordination, document picker, background tasks) is `@Sendable`.

## 10. Versioning

- `formatVersion` 1 is this file. Adding an optional field never bumps it, because readers ignore unknown keys and keep them. A change an older reader cannot ignore safely bumps it.
- A reader refuses a larger `formatVersion` before reading anything else, with the exact text in section 3.
- `settingsVersion` and `stateVersion` are informational in version 1.

## 11. Fixtures

`Resources/library-backup/` holds the shared fixtures, regenerated by `make_fixtures.py` (deterministic: the bytes only change when the script does). `expected.json` states what each fixture must produce, and both halves assert it.

| file | contents |
|---|---|
| `data-only.echoleaf-backup` | `data`, platform `ios`: two books (one with the existing `sync-backup-annotations` sync file byte for byte, one ebook-only), annotations, places, settings with unknown keys and a custom theme with an unknown trailing field |
| `with-files.echoleaf-backup` | `data+files`, platform `android`: one tiny epub plus a one-second wav, state, no settings |
| `newer-format.echoleaf-backup` | `formatVersion` 2: must be refused with the exact newer-version text |
| `zip-slip.echoleaf-backup` | an entry named `../escape.txt`: must be refused and write nothing |
| `not-a-backup.echoleaf-backup` | not a zip: the malformed-file error |
| `no-manifest.echoleaf-backup` | a zip without `manifest.json`: the malformed-file error |

The halves add one round-trip backup each from their own real app once they exist (`ios-roundtrip`, `flutter-roundtrip`), and each half restores the other's.
