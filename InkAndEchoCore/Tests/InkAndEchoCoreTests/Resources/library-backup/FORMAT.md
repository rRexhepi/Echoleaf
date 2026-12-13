# Echoleaf library backup format, version 1 (revision 3, after the r41-format and r41-final reviews)

Brief 41. Both halves, Swift (`b41`) and Dart (`c41`), implement exactly this and test against the fixtures beside it. Where this file says "as today", the existing code is the definition. Where the code and this file disagree on a fact about existing behaviour, the code wins: tell the coordinator.

Canonical copy: `InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/library-backup/FORMAT.md` (tracked, next to the fixtures). `.claude/brief41/shared/library-backup-format.md` is a pointer to it.

## 1. Facts found in the code

1. **No stored fingerprint exists on either platform.** `Book` and `StoredBook` hold no hash. Existing identity, computed on demand and proven identical across platforms by shared fixtures:
   - `wordListSha256`: `SyncBackup.wordListSHA256(segments)` and Dart `bookWordListSha256(segments)`. It identifies the parsed text.
   - `audio.sha256`: as `SyncBackup.make` writes it today: the digest of the audio file as the app stores it, except that a file the app converted from OGG takes the original's digest (`ConvertedAudiobookSource.originalDigest`, read from the `audio-source.json` sidecar). Stitched audio keeps the stitched file's digest, plus `partsSha256` for the original parts.
   This format adds no model field for a fingerprint.
2. **No library name and no collections** exist on any platform. `libraryName` and `collections` are optional manifest fields, omitted by writers, ignored and kept by readers. The default file name uses "Echoleaf Library".
3. **Annotations have no edit time** (only `createdAt`). This format adds an optional `updatedAt` (section 5 and section 12).
4. **Settings differ in storage and encoding.** Swift writes `UserDefaults`, Dart `SharedPreferences`. See section 6.
5. **A book may have no audio and no alignment.** The per-book sync file needs both, so every book carries a `state.json` and the sync file is optional.
6. **Both apps keep one audio file per book** (stitched at attach time). Several audio files per book are allowed by the manifest but v1 writers write exactly one.
7. **Annotations whose anchor no longer resolves** have no portable form (`Annotation.shared` returns nil). They cannot be backed up. The backup summary reports "N notes could not be backed up" (section 7, B4).

## 2. Archive

A ZIP file named `<Library name or "Echoleaf Library"> <YYYY-MM-DD>.echoleaf-backup` (the name made safe as `SyncBackup.fileStem` does).

```
manifest.json
settings.json                        (only when settingsIncluded)
library/<key>/state.json             every book
library/<key>/sync.inkecho-sync.json only when the book has audio and an alignment (as today, unchanged)
library/<key>/cover.<ext>            optional
files/<key>/book.<ext>               contents "data+files" only
files/<key>/audio.<ext>              contents "data+files" only, one file in v1
```

JSON entries are Deflate, media and ebook entries Stored. `<key>` is chosen by the writer, matches `^[a-z0-9][a-z0-9-]{0,63}$` and is unique. It is a path component only, never an identity.

**zip64:** readers on both platforms must read zip64 archives. Flutter writers may refuse to write a `data+files` backup whose total archive would exceed 4 GiB, with the exact message **"Books and audio are too big to save in one backup here. Back up library data only."** (the limit is the total size, because offsets need zip64 as well as sizes). Swift writes zip64 when needed. Data-only must always work on every platform.

Unknown entries are ignored and allowed (never an error). They are never written to disk.

**Dates:** written as ISO 8601 UTC with milliseconds, `2026-12-12T10:00:00.000Z`. Readers accept timestamps with or without fractions and with `Z` or an offset. Comparisons between two timestamps use millisecond precision (as `SyncBackup.Progress.compareUpdatedAt` does). The embedded sync file keeps its own existing date encoding (seconds for `createdAt`).

**Null and absent are the same** for every optional field everywhere in this format (`libraryName`, `place`, `lastReadAt`, `updatedAt`, and so on). Writers omit unknown values.

## 3. manifest.json

```json
{
  "format": "echoleaf-library-backup",
  "formatVersion": 1,
  "createdAt": "2026-12-12T10:00:00.000Z",
  "app": { "platform": "ios", "version": "0.9.0" },
  "contents": "data",
  "settingsIncluded": true,
  "sizes": { "dataBytes": 123456, "filesBytes": 0 },
  "books": [ { ...book entry... } ]
}
```

- Read order: first the `format` value, then `formatVersion`. A `formatVersion` larger than the reader supports is refused with exactly **"This backup was made by a newer Echoleaf. Update the app to restore it."** (checked even if `format` is missing or wrong). `formatVersion` must be a JSON integer with no fraction and no exponent: `1.0`, `0`, a string or a negative number is malformed on both platforms.
- `format` must equal `echoleaf-library-backup`.
- `app.platform`: `ios|macos|android|linux|windows`. Unknown values are accepted and kept.
- `contents`: `"data"` or `"data+files"`.
- `sizes`: the writer's estimate, used for the size preview and the free-space check. Informational for readers.
- Unknown keys are ignored.

### Book entry

```json
{
  "key": "5b1c7e0a-...",
  "title": "Fixture", "author": "Test Author",
  "addedAt": "2026-12-01T09:00:00.000Z", "lastReadAt": "2026-12-07T13:15:00.123Z",
  "fingerprint": { "wordListSha256": "...64 hex...", "ebookFileSha256": "...64 hex..." },
  "ebook": { "extension": "epub" },
  "audio": { "sha256": "...", "durationSeconds": 3.5, "originalFileName": "Fixture.m4b",
             "partsSha256": null, "extension": "m4b" },
  "hasSync": true,
  "cover": { "path": "library/<key>/cover.jpg" },
  "files": { "ebook": { "path": "files/<key>/book.epub", "bytes": 1234, "sha256": "..." },
             "audio": [ { "path": "files/<key>/audio.m4b", "bytes": 5678, "sha256": "..." } ] }
}
```

- `fingerprint.wordListSha256` is required. `ebookFileSha256` is optional and recommended: SHA-256 of the **stored copy** of the ebook file (`book.<ext>` as the app keeps it, which on Flutter desktop can be a Calibre-converted file, never the file the user picked). Streamed, never loaded whole.
- Validation (a failure makes that one book malformed: skipped and reported, the rest restore): `wordListSha256` and `ebookFileSha256` match `^[0-9a-f]{64}$`; `ebook.extension` is one of `epub|mobi|pdf`; `audio.extension` matches `^[a-z0-9]{1,8}$`; every `path` equals the fixed name for its key (`files/<key>/book.<ebook.extension>`, `files/<key>/audio.<audio.extension>` for v1, `library/<key>/cover.<jpg|png>`). Entries are looked up by that fixed name only. Readers never build a path from any other archive string.
- `audio` is absent for a book without audio. `audio.sha256` and `partsSha256` follow the rule in section 1 and are what `SyncBackup.restore` verifies. When `hasSync` is true and these differ from the sync file's own `audio` fields, the book's sync data is skipped with a reason (the rest of the book restores). Verification of attached audio always uses the sync file's own fields.
- `hasSync`: whether `library/<key>/sync.inkecho-sync.json` exists. If true and it is missing, the book's sync is skipped with a reason.
- `cover`: the format is detected from the file's bytes (jpg, png, or other images the app can show), never from the extension. Flutter stores covers with no extension; its writer sniffs the type and names the entry `cover.jpg` or `cover.png`, converting a cover of another type to jpg.
- `files.audio` in v1: exactly one entry, at the fixed path. A reader that meets more than one entry treats that book as malformed (skipped and reported). Several audio files are reserved for a later format version, which would define their names.
- An empty `files.audio` list means the book has no audio, the same as leaving the key out; writers never write an empty list.
- `files.audio[*].sha256` is the digest of the file as stored in the archive. It equals `audio.sha256` except for audio the app converted from OGG, where `audio.sha256` is the original's digest and `state.json` carries the converted-source sidecar.
- Unknown keys are ignored.
- A restored (imported) book takes `title`, `author`, `addedAt` and `lastReadAt` from the manifest.

**Validation, identical on both platforms.** Manifest: `format` and `formatVersion` as above (a `formatVersion` of `2.0` is malformed, not newer); `createdAt` is required (a missing or unparseable date refuses the archive); `app` is optional (missing means platform unknown); `settingsIncluded` missing means false; `contents` must be `data` or `data+files`; `books` must be an array. Book entry: `key`, `title` (string), `author` (string, may be empty), `fingerprint.wordListSha256` and `ebook.extension` are required; `hasSync` must be a bool when present and defaults to false; `files.*.bytes` is required when `files` is present; `audio.originalFileName` missing means absent (a reader that needs a display name uses `audiobook.<ext>`). A violation makes that book malformed (skipped and reported), except the manifest rules, which refuse the archive.

## 4. Fingerprint and matching (normative for both halves)

Two books are the same book when `ebookFileSha256` is equal (both present), or `wordListSha256` is equal.

Matching, identical on both platforms:

1. For each backup book, compare `ebookFileSha256` with the streamed hash of each local ebook file.
2. For local books not matched in step 1 whose normalized title and normalized author both equal the backup book's, compute `wordListSha256` and compare. (Swift parses each such book. Dart reads the stored segments.) Normalized = lowercase plus whitespace runs collapsed to one space and trimmed. No NFC step.
3. The restore reuses the matches the summary showed. It does not match again.
4. A backup book's candidates are all local books matched in step 1 for it plus every other local book that passes the title, author and word-list check of step 2 (a local book matched by another backup book still counts as a candidate). Several candidates: pick the one most recently read (latest saved position or `lastOpenedAt`), then the earliest `addedAt`.
5. Two backup books match one local book: both merge into it, in manifest order, and neither is imported again.
6. If the match was by file hash only (the word-list hashes differ, the same file parsed differently on two platforms), the book is the same book but its word indexes are not comparable: the place and the sync data are skipped (P0), annotations are still merged (section 7).

A Flutter desktop import that Calibre converts (a PDF stored as an EPUB) also records the SHA-256 of the file the user picked (or extracted from an archive) in a sidecar `ebook-source.sha256` beside the book. A local book counts that hash as a second file hash in step 1, and a pending entry is matched by it on import, so an Apple PDF's backup data finds the converted copy. A with-files backup written from such a book writes its stored (converted) copy as `files/<key>/book.<ext>` and puts both hashes in the fingerprint: `ebookFileSha256` (stored copy) and optional `ebookSourceSha256` (the original file).

On import (pending entries, section 8) both hashes of the new book are known for free and entries are found without the title prefilter.

The audio check is separate and unchanged: an alignment applies only when the attached audio's digest verifies against `audio.sha256` (and `partsSha256`) through the existing restore routine. Dart gains the converted-source branch (section 12).

## 5. library/<key>/state.json

Authoritative for annotations and the place. The copies inside `sync.inkecho-sync.json` (written by today's exporter) are ignored on a library restore.

```json
{
  "stateVersion": 1,
  "annotations": [ { "id": "...", "kind": "highlight", "color": "sage", "note": null, "quote": "me",
      "segmentId": "chapter-1", "paragraphIndex": 0, "quoteStart": 5, "quoteEnd": 7,
      "createdAt": "2026-12-06T18:30:00.000Z", "updatedAt": "2026-12-06T18:30:00.000Z" } ],
  "place": { "wordIndex": 2, "audioSeconds": null, "percent": 33, "updatedAt": "2026-12-07T13:15:00.123Z" },
  "chapters": { "chapters": [ { "title": "Part 1", "startSeconds": 0 } ], "partsSha256": null },
  "convertedSource": { "sourceSHA256": "...", "convertedSHA256": "..." },
  "audioOriginalName": "Fixture.m4b"
}
```

- `annotations` items are `SharedAnnotation` plus the optional `updatedAt`. Both decoders turn an unknown `kind` into highlight and an unknown `color` into amber and ignore unknown keys inside an item, so extra keys in an item are not preserved. A damaged item (missing id, bad anchor, bad date) is skipped and counted in the end summary, the rest restore. `updatedAt` is omitted when unknown. It is set on every edit of a note or colour from this release on.
- `place` is `SyncBackup.Progress`. `wordIndex` is the book-global word index.
- `chapters`, `convertedSource` and `audioOriginalName` are the existing sidecars (`chapters.json`, `audio-source.json`, `audio-original-name.txt`), written back beside restored audio. On Flutter `audioOriginalName` is `StoredBook.audioOriginalFileName` (no sidecar file) and `convertedSource` is read and written as `audio-source.json` beside the audio.
- A manifest book whose `state.json` is missing or unreadable is malformed (skipped and reported).
- Unknown keys are ignored. Unknown keys of a book entry or a state that a pending entry stores are not kept.

`library/<key>/sync.inkecho-sync.json` is byte for byte what today's exporter writes. Do not change its schema or the AlignmentMap inside it.

## 6. settings.json

```json
{ "settingsVersion": 1,
  "values": { "reader.theme": "custom", "reader.customColors": "F4EFE6:1F1A14:B05A2A/leaf/accent/gilt/futurefield" },
  "platform": { "apple": { "inkandecho.librarySort": "lastRead" }, "flutter": { "inkandecho.pageTurnMode": "slide" } } }
```

`values` holds canonical keys. `platform.apple` and `platform.flutter` hold raw preference keys exactly as that family stores them (Apple family = iOS, iPadOS, Mac; Flutter family = Android, Windows, Linux). A reader applies only the section of its own family. A writer includes the keys that are **present** in the device's store, and restore never fills a default over an absent key. The one exception: restoring the app appearance while the device's reader theme is unset stores the reader theme currently in use, so the reader looks the same as before the restore.

**Numbers:** a number key accepts any integer-valued JSON number (Swift writes `1.0` as `1`). Flutter stores numbers with `setDouble(value.toDouble())`.

### Canonical keys

| canonical key | type and values | Apple key and encoding | Flutter key and encoding |
|---|---|---|---|
| `appearance.mode` | `reading` `light` `dark` `system` | `inkandecho.theme`: `readingTheme` `light` `dark` `matchDevice` | `inkandecho.theme`: `reading` `light` `dark` `system`. Restore through `saveAppThemeChoice` (it sets the migration flag, else a raw `system` reads as `reading`) |
| `reader.theme` | `paper` `white` `sepia` `sage` `mist` `blush` `slate` `midnight` `amberNight` `dark` `black` `system` `custom` | `inkandecho.reader.theme` | same key and names |
| `reader.customColors` | one opaque string | `inkandecho.reader.customColors` | same key |
| `reader.font` | `literata` `sourceSerif` `newYork` `atkinson` | `inkandecho.reader.font` | same key. `newYork` is Apple only |
| `reader.size` | number 14 to 32 | `inkandecho.reader.size` | same key |
| `reader.lineSpacing` | one of 1.2, 1.5, 1.7, 2.0 | `inkandecho.reader.lineSpacing` | same key. Any other value is kept, not applied |
| `reader.margins` | `narrow` `normal` `wide` | same | same |
| `reader.twoPages` | `auto` `always` `never` | `inkandecho.reader.twoPages`: `Auto` `Always` `Never` | same key, lowercase |
| `reader.justify` `reader.indent` `reader.dropCap` | bool | `inkandecho.reader.justify` `.indent` `.dropCap` | same keys |
| `reader.scroll` | bool | `inkandecho.paginated` is the inverse (`scroll = !paginated`) | `inkandecho.reader.scroll` |
| `readAlong.mode` | `off` `word` `sentence` | `inkandecho.readAlongMode` | same |
| `alignment.choice` | `normal` `fast` `light` `lightFast` | `inkandecho.alignmentChoice` | same |
| `playback.rate` | number | `inkandecho.playbackRate` | same |
| `annotations.defaultColor` | `amber` `sage` `rose` `slate` `plum` | `inkandecho.defaultHighlightColor` | same |

Platform sections: `apple`: `inkandecho.backgroundAudio`, `inkandecho.animationsEnabled`, `inkandecho.showDuoCover`, `inkandecho.librarySort`. `flutter`: `inkandecho.pageTurnMode`, `inkandecho.swipeToFlipEnabled`. (The watch keeps its own defaults, the phone cannot read them: not backed up.) A half may add keys to its own section without a version bump.

Never backed up: `inkandecho.hasCompletedOnboarding`, `inkandecho.lastOpenedBookID`, `inkandecho.playingBookID`, `inkandecho.demoBookID`, `inkandecho.didMigratePalimpsest`, `inkandecho.readerControlsHintShown`, `inkandecho.reader.settingsTab`, watch keys, update-check state, any path, token or URL, and the two backup keys below.

### Keeping what a build cannot apply

A reader applies what it knows. Everything else (including an own-family platform key whose value this build cannot use) goes to the kept store, preference `inkandecho.backup.keptSettings` (a JSON string):

```json
{ "values":   { "<canonical key>": { "value": <json>, "deviceValueAtRestore": <json or absent> } },
  "platform": { "apple": { "<raw key>": <json> }, "flutter": { } } }
```

- An unknown canonical key, or a known key whose value this platform cannot apply (a font it lacks, a line spacing off the list, a custom theme string it cannot parse), is stored with the device's own value at restore time (`deviceValueAtRestore`). The other family's `platform` section is stored as is. Per key, the latest restore replaces the stored entry. Other keys stay.
- On the next backup, a kept `values` entry is written out while the device's current value for that key still equals `deviceValueAtRestore` (the user has not changed it since), otherwise the device's own value is written. Unknown canonical keys and the other family's section are written as stored.
- Restoring settings while views hold their stored values must update the live UI state (Swift `@AppStorage` observers, Dart settings notifiers), not only the store. That includes a restored playback rate reaching a book that is already loaded.

### The custom theme string

The string (`PAGE:TEXT[:ACCENT]` plus `/tip/color/finish`) is one opaque value on both platforms. To make a round trip through a build that does not know a later field possible, both parsers change (section 12): when the string has four or more `/` sections they read sections 1 to 3 as today and ignore the rest. Flutter writes `inkandecho.reader.customColors` only when the custom colours were edited, never as a side effect of saving another reader setting. Builds already shipped cannot preserve unknown trailing fields. The fixtures use `F4EFE6:1F1A14:B05A2A/leaf/accent/gilt/futurefield`, and both halves assert the bookmark parses as leaf and gilt.

Two more device keys, never exported: `inkandecho.backup.lastBackupAt` (ISO string, "Last backup" under the buttons) and `inkandecho.backup.keptSettings`.

## 7. Restore: merge rules (never deletes)

Nothing that exists only on this device is removed: no book, annotation, place, alignment or setting.

**Books**
- B1: a backup book matching a local book (section 4) merges into it. A backup book that matches nothing: with files, it is imported from the archive (the stored ebook, its audio and sidecars, the cover) and then merged like a local book; if that import fails (a PDF on Linux or Windows without Calibre, a damaged file), the book becomes a pending entry with a reason. Without files, it becomes a pending entry.
- B2: a failure in one book never stops the rest. The end summary lists skipped books with the reason.
- B3: writes are atomic per book (one save per book, files staged and moved into place, the rule the existing attach and import code uses).
- B4: the backup summary counts "N notes could not be backed up" for annotations that have no portable form.
- B5: a matched book that has no audio and whose backup has files gets the archive's audio and sidecars. A matched book with audio keeps its own.

**Annotations (per book)**
- M1: new items are added by `AnnotationMerge.plan` exactly as today (the duplicate key is kind, segmentId, paragraphIndex, quoteStart, quoteEnd and note, with quote-based relocation), with `sameBook` = (word-list hashes equal).
- M2: a pre-pass before M1 matches by exchange id (Swift `Annotation.exchangeID`, Dart `Annotation.id`). Compare only `color`, `note` and `kind`. If the incoming `updatedAt ?? createdAt` is strictly newer (milliseconds) than the local one, replace those three fields and set the local `updatedAt` to the incoming one. Anchors (segmentId, paragraph, offsets) always stay local. If the three fields are already equal but the incoming time is newer, adopt the incoming `updatedAt` (so a later restore is idempotent). Equal times, or no timestamps on either side: local stays. A matched id is then skipped by M1.
- M3: never delete, no tombstones.

**Place (per book, brief 40 C9 meaning, decided from stored data because a restore has no open reader)**
- P0: the place is skipped unless the word-list hashes are equal.
- P1: "no local place" = no saved progress, or the saved place resolves to the very start of the book with saved audio 0. The place is resolved through the platform's existing fallbacks, never `?? 0` on a missing word index alone: Swift uses `bookWordIndex`, else the chapter anchor (`currentCFI` plus `firstWordIndex`); Dart uses `currentGlobalWordIndex`, else the word index of (segment, word) via `globalWordIndexFor`, and also requires `currentPageInChapter == 0` (the brief 40 `_savedPlaceIsStart` meaning). A legacy book with a real place and no stored global index is therefore never "at the start". Then the backup's place is taken. It is stored with the backup's `updatedAt`, not now. The word index converts to the stored place representation as `SyncBackupPlace` does today.
- P2: both have a place and they differ (book-global word index after clamping to the local word count): one choice covers the whole restore, "Keep my places here" (default) or "Use the backup's places". Shown only when at least one book differs. Never asked per book.
- For a book this restore itself imported, P2 does not apply: between the place waiting entries put there and the backup's place, the newer `updatedAt` wins (a tie takes the backup's, with its audio position), and the places choice is not asked.
- A backup place that is taken (by P1, P2 or the line above) replaces the audio position too: when it has no `audioSeconds`, the saved audio position is dropped, so audio and page cannot disagree and audio starts from the word.
- P3: equal places: nothing.

**Sync data (alignment, transcript)**
- S1: a book with its audio here (matched, or restored from files) and no local alignment gets the backup's sync data through today's `SyncBackup.restore` rules (audio digest, same-book check, transcript rebuild when the text differs).
- S2: a book here without matching audio keeps the sync data as a pending entry waiting for audio (section 8), also when audio is attached but does not verify ("waiting for the matching audio").
- S3: **a local alignment is never replaced.** The backup's transcript goes into the transcript cache only when the cache has no entry for that audio and model. The summary says "kept this device's sync".

**Settings**
- T1: one switch, "Also restore settings and themes", default on, shown only when `settingsIncluded`. Off means `settings.json` is not read, not even into the kept store.
- T2: on: known keys are applied (a key absent from the backup is untouched), the rest go to the kept store (section 6).

## 8. Pending entries

`pending.json`:

```json
{ "pendingVersion": 1, "receivedAt": "...", "backupCreatedAt": "...",
  "stage": "waitingForEbook", "bookId": null, "title": "Fixture One",
  "fingerprint": { "wordListSha256": "...", "ebookFileSha256": "..." },
  "placesChoice": "keepMine", "reason": null }
```

- `stage`: `waitingForEbook` (the ebook is not here) or `waitingForAudio` (the book is here, `bookId` is its local id, the audio is missing or did not verify). `reason` is a short text when the entry exists because of a failure.
- Location: Apple `Application Support/InkAndEcho/PendingBackup/<folder>/`, Flutter `<app support>/PendingBackup/<folder>/`. `<folder>` is the validated `wordListSha256` for `waitingForEbook`, and `book-<bookId>` for `waitingForAudio` (the id must match `^[a-z0-9-]{1,64}$`). An entry holds only `pending.json`, `state.json`, `sync.inkecho-sync.json` and `cover.<ext>`, written through staging and a rename. Nothing else from the archive is copied.
- A second backup for the same folder merges into it by the section 7 rules (newer `updatedAt` wins, never delete). The existing sync file stays unless there is none. On equal `backupCreatedAt` the incoming `placesChoice` wins (the person's latest pick). The merged entry keeps the existing `ebookFileSha256` when it has one (else the incoming one), takes the newer backup's `placesChoice` and `backupCreatedAt`, and never replaces a folder it cannot read (an unknown stage, a damaged state): then the restore of that book reports "waiting entry from a newer version kept" and skips it.
- On every ebook import (any path, including re-import after removing a book), the import finds `waitingForEbook` entries by either hash, applies **every** matching entry oldest `backupCreatedAt` first (state through M1 to M3 and P0 to P3 with the entry's `placesChoice`, then the sync data if the audio is here), shows **"Restored from your library backup: <title>"**, and, if the entry has sync data but no verified audio, turns it into a `waitingForAudio` entry with this book's id.
- When a restore brings its own sync for a book (same word list) and installs that book's audio, an older `book-<bookId>` entry is not applied first (and is deleted only when this restore installed the audio, or the sync was applied, kept local, or failed for good, in a restore that attached audio to that book): this backup's sync goes through S1/S3, then the entry is deleted. When the sync read fails permanently (damaged, or no transcript can fix it), the entry is deleted too. A `waitingForAudio` entry whose book no longer exists is moved onto the next import of the same text (matched by either hash).
- On every audio attach, the entry `book-<bookId>` is looked up; if the sync file verifies against the attached audio (existing routine) it is applied by S1/S3 and the entry is deleted. A non-verifying audio leaves the entry alone.
- Settings > Backup & Restore lists "Waiting for their files: N books" with the titles and "Forget" (one, or all). Forget deletes entries and nothing else.

## 9. Safety rules (both halves)

- **Names:** reject the whole archive ("This is not a valid Echoleaf backup.") if any entry name is absolute, has a `..` component, a backslash, a drive letter, a NUL or control character, or is a symlink (external attributes file type `0xA000`, whatever host made the entry). Readers build destination paths only from fixed names plus a validated `<key>`, never from an entry name.
- **Duplicates:** detect duplicate names from the raw central directory list (Dart `archive.find` silently merges them). Names compare equal ignoring ASCII case. Refuse the archive.
- **Stored and non-overlapping media:** a `files/*` entry that is not Stored (method 0), or whose uncompressed size differs from the manifest's `bytes`, or any two entries whose local-header-to-data ranges overlap, refuses the whole archive (Deflate bombs).
- **Integrity:** check CRC-32 while streaming (Dart's `archive` package does not verify it) and compare the streamed size with the central directory. A mismatch fails that entry (the book, or the whole archive for `manifest.json`).
- **Limits** (decompressed, enforced while streaming): `manifest.json` 4 MiB, `settings.json` 1 MiB, `state.json` 16 MiB, a sync file 64 MiB, a cover 16 MiB, any ebook 1 GiB, any audio file 16 GiB. At most 5,000 books, at most 20 entries per book, at most 1,000 unknown entries. The declared uncompressed sizes of `manifest.json`, `settings.json` and all `state.json` entries together must stay under 256 MiB. Sync files and covers are not totalled (each is capped alone and read one at a time), and unknown entries are never read. A book whose `state.json` is over its limit is left out of the backup with the reason `too large to include` (the rest of the backup is written). A book whose ebook is over 1 GiB is written without any files (neither ebook nor audio) and with the same reason. A writer checks the library's states total before copying any media, and refuses early with the writer-limit text. A writer must refuse to write an archive that its own readers would refuse (it checks the same limits and the same total, and says so before writing). Per-book entry count: every entry whose name starts with `library/<key>/` or `files/<key>/` for a manifest key counts for that book. Every other entry is unknown.
- **Media is streamed** to its destination in bounded chunks and hashed as it goes.
- **Malformed file** (not a zip, no manifest, bad JSON, wrong `format`) is one clear error, **"This is not a valid Echoleaf backup."**, never a crash, never a partial restore. The newer-version refusal keeps its own exact text.
- **Writing a backup:** build the whole file in a staging location, rename or copy it into place only when complete. Where a rename is not possible (Android picker URIs, an iOS export handoff), build in the app's temp folder, copy it, and delete the created document if anything fails. Cancel and failure delete every staging file. The destination never holds a partial file. Each book is read under the existing per-book file-operation guard (Swift `AlignmentCoordinator.beginBookFileOperation`, the Dart equivalent), so an alignment publish, an audio attach or a removal cannot change a book while it is written.
- **Disk space:** with files, refuse before writing when free space is below `dataBytes + filesBytes` plus 5 percent plus 64 MiB, counting the temp copy too when one is needed (about twice). When free space cannot be read (Dart has no API, some destinations report none), skip the pre-check, and treat out-of-space as a failure with cleanup. On restore, run the free-space check for the data part always, and for the files step when the backup has files.
- **Swift 6:** a closure handed to a system framework (file coordination, document picker, background tasks) is `@Sendable`.

## 10. Versioning

`formatVersion` 1 is this file. Adding an optional field never bumps it. A change an older reader cannot ignore safely bumps it. A reader refuses a larger `formatVersion` before anything else.

## 11. Fixtures

`Resources/library-backup/`, regenerated by `make_fixtures.py`. Tests assert content, never archive bytes (Deflate output depends on the zlib version). The committed files are not regenerated without a script change. `expected.json` states what each backup must produce, `merge-cases.json` holds the shared merge vectors (M1, M2, P0 to P3, S3), `applied-settings.json` the raw keys each platform must end with and keep, and `pending-sample.json` a sample `pending.json`.

| file | contents |
|---|---|
| `data-only.echoleaf-backup` | `data`, platform `ios`, two books (one with the existing sync file byte for byte), settings with unknown keys, a custom theme with a non-default bookmark and an unknown trailing field |
| `with-files.echoleaf-backup` | `data+files`, platform `android`, tiny epub, tiny wav, a cover, a non-null `convertedSource`, no settings |
| `edge-cases.echoleaf-backup` | unknown keys in a book entry and in a state, a damaged annotation item, a book whose `state.json` is missing |
| `newer-format`, `bad-format-value`, `bad-version-zero`, `bad-version-float` | manifest refusals |
| `no-manifest`, `not-a-backup` | malformed |
| `refused-dotdot`, `refused-absolute`, `refused-backslash`, `refused-drive`, `refused-symlink`, `refused-duplicate-case`, `refused-size-lie` | unsafe archives, each refused whole |

(A NUL in an entry name cannot be written by the generator and is covered by each half's unit test.) Each half adds a round-trip backup from its own app once it exists, and restores the other's.

## 12. Code changes this format requires (both halves)

- **Annotation `updatedAt`:** an optional field with a nil default on both platforms, set on every edit of note or colour. Swift: new `InkAndEchoSchemaV4` plus a lightweight stage (`SchemaVersions.swift` rules), existing data loads unchanged. Dart: optional field in the stored annotation JSON. `SharedAnnotation` gains an optional `updatedAt` for `state.json` only, the per-book sync file is unchanged.
- **Custom theme parsers:** read sections 1 to 3 when there are four or more `/` sections (`ReaderCustomTheme.init?(hex:)`, `CustomReaderThemeColors.tryParse`). Flutter writes `inkandecho.reader.customColors` only when the colours were edited.
- **Dart converted-source check:** the Dart restore reads `audio-source.json` beside the audio and accepts a digest match through it, as `ConvertedAudiobookSource.originalDigest` does in Swift, so an iPhone backup of converted audio verifies on Flutter.
- **Make public (Swift):** `SyncBackup.fileStem` and the wire-date helper `WireDate`.
- **Kept-settings store** and the live-UI update on restore (section 6).

## 13. Shared user-facing strings (both halves use these exactly, straight apostrophes)

- Malformed or unsafe archive: `This is not a valid Echoleaf backup.`
- Newer format: `This backup was made by a newer Echoleaf. Update the app to restore it.`
- Backup too big for the destination file system: `Books and audio are too big to save in one backup here. Back up library data only.`
- Not enough space (backup or restore): `There is not enough free space for this. It needs about {needed}.`
- Notice on import: `Restored from your library backup: {title}`
- Sync kept: `kept this device's sync`
- Sync waiting for audio: `waiting for the matching audio`
- Restore end summary lines, in this order, only the ones that apply: `Restored {n} book(s).` then `{m} waiting for their files.` (books whose ebook is not here) then `{k} here waiting for their audio.` (books here whose sync waits) then `Settings and themes restored.` or `Settings and themes not restored: {reason}.` then `{j} notes could not be restored.` then one line per skipped book `{title}: {reason}`. A book here whose sync waits counts as restored and in the `waiting for their audio` line only, never in `waiting for their files`.
- Backup end summary: `Backed up {n} book(s).` then `{j} notes could not be backed up.` when j is above zero.
- Writer refuses a library past the format's own limits (more than 5,000 books, or the manifest, settings and state total past 256 MiB): `This library has too much data for one backup here. Back up fewer books.`
- A book skipped in the backup summary: `{title}: {reason}` (same line shape as the restore summary). A single oversized sync file, cover or media file is left out with the reason `too large to include`, and the book itself is still backed up.
- Settings line when the switch is off: no settings line. When `settings.json` cannot be read: `Settings and themes not restored: could not be read.`
- A matched book whose waiting entry came from a newer version: restored (its notes and place merge), with the line `{title}: waiting entry from a newer version kept`.
- Plural: `Restored 1 book.` and `Restored {n} books.`
- Notes count: `{j} note could not be restored.` / `{j} notes could not be restored.` and `{j} note could not be backed up.` / `{j} notes could not be backed up.` Straight apostrophes everywhere ("Use the backup's places"). The not-enough-space text always carries the needed size.
