#!/usr/bin/env python3
"""Regenerates the shared library-backup fixtures (brief 41). Deterministic.

Run from anywhere:  python3 -I make_fixtures.py
Writes next to this script. Needs only the standard library.
"""
import hashlib
import io
import json
import struct
import zlib
import sys
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
RES = HERE.parent
STAMP = (2026, 12, 12, 0, 0, 0)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def word_list_sha256(segments):
    """Mirror of SyncBackup.wordListSHA256 / bookWordListSha256 for text whose
    separators are Unicode whitespace only (the fixtures use nothing else)."""
    h = hashlib.sha256()
    for seg_id, text in segments:
        for frame in (seg_id, " ".join(text.split())):
            raw = frame.encode("utf-8")
            h.update(f"{len(raw)}:".encode("ascii"))
            h.update(raw)
    return h.hexdigest()


def dumps(obj) -> bytes:
    return (json.dumps(obj, indent=2, ensure_ascii=False) + "\n").encode("utf-8")


def make_zip(entries, stored=()):
    """entries: list of (name, bytes). Names in `stored` use no compression."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for name, data in entries:
            info = zipfile.ZipInfo(name, STAMP)
            info.external_attr = 0o644 << 16
            info.create_system = 3
            info.compress_type = zipfile.ZIP_STORED if name in stored else zipfile.ZIP_DEFLATED
            z.writestr(info, data)
    return buf.getvalue()


def tiny_epub(title, chapters):
    """chapters: list of (idref, text). Deterministic minimal EPUB 3."""
    items = "".join(
        f'<item id="{i}" href="{i}.xhtml" media-type="application/xhtml+xml"/>' for i, _ in chapters
    )
    spine = "".join(f'<itemref idref="{i}"/>' for i, _ in chapters)
    opf = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
        f'<dc:identifier id="uid">urn:echoleaf:fixture:{sha256(title.encode())[:16]}</dc:identifier>'
        f"<dc:title>{title}</dc:title><dc:creator>Test Author</dc:creator><dc:language>en</dc:language>"
        '<meta property="dcterms:modified">2026-12-12T00:00:00Z</meta></metadata>'
        '<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
        f"{items}</manifest><spine>{spine}</spine></package>"
    )
    nav_items = "".join(f'<li><a href="{i}.xhtml">{i}</a></li>' for i, _ in chapters)
    nav = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
        f'<head><title>{title}</title></head><body><nav epub:type="toc"><ol>{nav_items}</ol></nav></body></html>'
    )
    container = (
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
        "</rootfiles></container>"
    )
    entries = [("mimetype", b"application/epub+zip"), ("META-INF/container.xml", container.encode()),
               ("OEBPS/content.opf", opf.encode()), ("OEBPS/nav.xhtml", nav.encode())]
    for i, text in chapters:
        body = (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>x</title></head>'
            f"<body><p>{text}</p></body></html>"
        )
        entries.append((f"OEBPS/{i}.xhtml", body.encode()))
    return make_zip(entries, stored=("mimetype",))


def silent_wav(seconds=1, rate=8000):
    n = seconds * rate
    data = b"\x80" * n
    header = b"RIFF" + struct.pack("<I", 36 + n) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, rate, rate, 1, 8)
    return header + b"data" + struct.pack("<I", n) + data


def make_zip_raw(entries):
    """entries: list of (name, bytes, external_attr or None, compress_type)."""
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for name, data, attr, ctype in entries:
            info = zipfile.ZipInfo(name, STAMP)
            info.external_attr = attr if attr is not None else 0o644 << 16
            info.create_system = 3
            info.compress_type = ctype
            z.writestr(info, data)
    return buf.getvalue()


def tiny_png():
    def chunk(tag, body):
        c = struct.pack(">I", len(body)) + tag + body
        return c + struct.pack(">I", zlib.crc32(tag + body) & 0xFFFFFFFF)
    raw = b"\x00\xc8\x96\x64"  # filter byte + one RGB pixel
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def percent(word, segments):
    total = sum(len(t.split()) for _, t in segments)
    return word * 100 // total


def main():
    sync_file = (RES / "sync-backup-annotations.inkecho-sync.json").read_bytes()
    sync = json.loads(sync_file)
    fixture_segments = [("chapter-1", "Call me Ishmael."), ("appendix-\U0001F33F", "Café déjà vu.")]
    assert word_list_sha256(fixture_segments) == sync["book"]["wordListSha256"], "hash mirror drifted"

    annotations = []
    for item in sync["annotations"]:
        item = dict(item)
        item["updatedAt"] = item["createdAt"]
        annotations.append(item)

    key1 = "00000000-0000-4000-8000-0000000000a1"
    book1 = {
        "key": key1, "title": "Fixture", "author": "Test Author",
        "addedAt": "2026-12-01T09:00:00.000Z", "lastReadAt": "2026-12-07T13:15:00.123Z",
        "fingerprint": {"wordListSha256": sync["book"]["wordListSha256"],
                        "ebookFileSha256": sha256(b"fixture-one-ebook-placeholder")},
        "ebook": {"extension": "epub"},
        "audio": {"sha256": sync["audio"]["sha256"], "durationSeconds": sync["audio"]["durationSeconds"],
                  "originalFileName": sync["audio"]["originalFileName"],
                  "partsSha256": sync["audio"]["partsSha256"], "extension": "m4b"},
        "hasSync": True,
    }
    state1 = {
        "stateVersion": 1, "annotations": annotations, "place": sync["progress"],
        "chapters": {"chapters": [{"title": "Part 1", "startSeconds": 0}, {"title": "Part 2", "startSeconds": 1.75}],
                     "partsSha256": sync["audio"]["partsSha256"]},
        "audioOriginalName": "Fixture.m4b",
    }

    seg2 = [("chapter-1", "Some years ago never mind how long precisely."), ("chapter-2", "Having little money in my purse.")]
    key2 = "00000000-0000-4000-8000-0000000000b2"
    book2 = {
        "key": key2, "title": "Fixture Two", "author": "Test Author",
        "addedAt": "2026-12-02T09:00:00.000Z",
        "fingerprint": {"wordListSha256": word_list_sha256(seg2),
                        "ebookFileSha256": sha256(b"fixture-two-ebook-placeholder")},
        "ebook": {"extension": "epub"}, "hasSync": False,
    }
    state2 = {
        "stateVersion": 1,
        "annotations": [{
            "id": "FIXTURE2-NOTE-0001", "kind": "note", "color": "amber", "note": "second book note",
            "quote": "Some years ago", "segmentId": "chapter-1", "paragraphIndex": 0,
            "quoteStart": 0, "quoteEnd": 14, "createdAt": "2026-12-08T10:00:00.000Z",
            "updatedAt": "2026-12-09T11:30:00.000Z",
        }],
        "place": {"wordIndex": 4, "audioSeconds": None, "percent": percent(4, seg2),
                  "updatedAt": "2026-12-09T11:30:00.000Z"},
    }

    custom = "F4EFE6:1F1A14:B05A2A/leaf/accent/gilt/futurefield"
    settings = {
        "settingsVersion": 1,
        "values": {
            "appearance.mode": "reading", "reader.theme": "custom", "reader.customColors": custom,
            "reader.font": "newYork", "reader.size": 20, "reader.lineSpacing": 1.7, "reader.margins": "wide",
            "reader.twoPages": "auto", "reader.justify": True, "reader.indent": False, "reader.dropCap": True,
            "reader.scroll": False, "readAlong.mode": "word", "alignment.choice": "normal",
            "playback.rate": 1.25, "annotations.defaultColor": "sage",
            "reader.futureKnob": {"level": 3, "mode": "x"},
        },
        "platform": {
            "apple": {"inkandecho.librarySort": "title", "inkandecho.backgroundAudio": True},
            "flutter": {"inkandecho.pageTurnMode": "slide"},
        },
    }

    manifest = {
        "format": "echoleaf-library-backup", "formatVersion": 1,
        "createdAt": "2026-12-12T10:00:00.000Z", "app": {"platform": "ios", "version": "0.9.0"},
        "contents": "data", "settingsIncluded": True,
        "sizes": {"dataBytes": len(sync_file), "filesBytes": 0},
        "books": [book1, book2], "futureTopLevel": {"kept": True},
    }
    (HERE / "data-only.echoleaf-backup").write_bytes(make_zip([
        ("manifest.json", dumps(manifest)), ("settings.json", dumps(settings)),
        (f"library/{key1}/state.json", dumps(state1)), (f"library/{key1}/sync.inkecho-sync.json", sync_file),
        (f"library/{key2}/state.json", dumps(state2)),
        ("notes/readme.txt", b"unknown entries are ignored but allowed\n"),
    ]))

    # With files: tiny epub, tiny wav (declared as converted from an ogg), a cover.
    ch0 = [("chapter-1", "The quick brown fox jumps over the lazy dog."), ("chapter-2", "Pack my box with five dozen liquor jugs.")]
    epub = tiny_epub("Tiny Files Book", ch0)
    # The importers name segments <idref>_<fragment> when the nav lists a chapter
    # (here "_0"). Confirmed against the Swift and Dart importers.
    ch = [(f"{i}_0", t) for i, t in ch0]
    wav = silent_wav()
    png = tiny_png()
    key3 = "00000000-0000-4000-8000-0000000000c3"
    original_digest = sha256(b"tiny.ogg original placeholder")
    book3 = {
        "key": key3, "title": "Tiny Files Book", "author": "Test Author",
        "addedAt": "2026-12-03T09:00:00.000Z",
        "fingerprint": {"wordListSha256": word_list_sha256(ch), "ebookFileSha256": sha256(epub)},
        "ebook": {"extension": "epub"},
        "audio": {"sha256": original_digest, "durationSeconds": 1.0, "originalFileName": "tiny.ogg",
                  "extension": "wav"},
        "hasSync": False,
        "cover": {"path": f"library/{key3}/cover.png"},
        "files": {"ebook": {"path": f"files/{key3}/book.epub", "bytes": len(epub), "sha256": sha256(epub)},
                  "audio": [{"path": f"files/{key3}/audio.wav", "bytes": len(wav), "sha256": sha256(wav)}]},
    }
    state3 = {
        "stateVersion": 1,
        "annotations": [{
            "id": "FIXTURE3-HL-0001", "kind": "highlight", "color": "rose", "note": None, "quote": "quick brown",
            "segmentId": "chapter-1_0", "paragraphIndex": 0, "quoteStart": 4, "quoteEnd": 15,
            "createdAt": "2026-12-10T10:00:00.000Z", "updatedAt": "2026-12-10T10:00:00.000Z",
        }],
        "place": {"wordIndex": 3, "audioSeconds": 0.4, "percent": percent(3, ch),
                  "updatedAt": "2026-12-10T10:05:00.000Z"},
        "convertedSource": {"sourceSHA256": original_digest, "convertedSHA256": sha256(wav)},
        "audioOriginalName": "tiny.ogg",
    }
    manifest3 = {
        "format": "echoleaf-library-backup", "formatVersion": 1, "createdAt": "2026-12-12T10:30:00.000Z",
        "app": {"platform": "android", "version": "0.9.0"}, "contents": "data+files",
        "settingsIncluded": False,
        "sizes": {"dataBytes": len(dumps(state3)) + len(png), "filesBytes": len(epub) + len(wav)},
        "books": [book3],
    }
    media = (f"files/{key3}/book.epub", f"files/{key3}/audio.wav", f"library/{key3}/cover.png")
    (HERE / "with-files.echoleaf-backup").write_bytes(make_zip([
        ("manifest.json", dumps(manifest3)), (f"library/{key3}/state.json", dumps(state3)),
        (f"library/{key3}/cover.png", png),
        (f"files/{key3}/book.epub", epub), (f"files/{key3}/audio.wav", wav),
    ], stored=media))

    # Edge cases: unknown keys, a damaged annotation, a book without state.json.
    keyA, keyB = "00000000-0000-4000-8000-0000000000d4", "00000000-0000-4000-8000-0000000000e5"
    segA = [("chapter-1", "Alpha beta gamma delta.")]
    bookA = {"key": keyA, "title": "Edge A", "author": "Test Author", "addedAt": "2026-12-04T09:00:00.000Z",
             "fingerprint": {"wordListSha256": word_list_sha256(segA)}, "ebook": {"extension": "epub"},
             "hasSync": False, "futureBookKey": {"x": 1}}
    bookB = {"key": keyB, "title": "Edge B", "author": "Test Author", "addedAt": "2026-12-05T09:00:00.000Z",
             "fingerprint": {"wordListSha256": sha256(b"edge-b-text")}, "ebook": {"extension": "epub"},
             "hasSync": False}
    stateA = {
        "stateVersion": 1, "futureStateKey": [1, 2],
        "annotations": [
            {"id": "EDGE-OK-1", "kind": "highlight", "color": "amber", "note": None, "quote": "Alpha beta",
             "segmentId": "chapter-1", "paragraphIndex": 0, "quoteStart": 0, "quoteEnd": 10,
             "createdAt": "2026-12-06T10:00:00.000Z", "futureItemKey": "dropped"},
            {"kind": "highlight", "color": "amber", "quote": "no id", "segmentId": "chapter-1",
             "paragraphIndex": 0, "quoteStart": None, "quoteEnd": None, "createdAt": "2026-12-06T10:01:00.000Z"},
        ],
    }
    edge_manifest = {
        "format": "echoleaf-library-backup", "formatVersion": 1, "createdAt": "2026-12-12T11:00:00.000Z",
        "app": {"platform": "linux", "version": "0.9.0"}, "contents": "data", "settingsIncluded": False,
        "sizes": {"dataBytes": 0, "filesBytes": 0}, "books": [bookA, bookB],
    }
    (HERE / "edge-cases.echoleaf-backup").write_bytes(make_zip([
        ("manifest.json", dumps(edge_manifest)), (f"library/{keyA}/state.json", dumps(stateA))]))

    # Manifest refusals.
    empty = dict(manifest, books=[], settingsIncluded=False)
    (HERE / "newer-format.echoleaf-backup").write_bytes(make_zip([("manifest.json", dumps(dict(empty, formatVersion=2)))]))
    (HERE / "bad-format-value.echoleaf-backup").write_bytes(make_zip([("manifest.json", dumps(dict(empty, format="something-else")))]))
    (HERE / "bad-version-zero.echoleaf-backup").write_bytes(make_zip([("manifest.json", dumps(dict(empty, formatVersion=0)))]))
    raw_float = dumps(empty).replace(b'"formatVersion": 1,', b'"formatVersion": 1.0,')
    assert b"1.0," in raw_float
    (HERE / "bad-version-float.echoleaf-backup").write_bytes(make_zip([("manifest.json", raw_float)]))
    (HERE / "no-manifest.echoleaf-backup").write_bytes(make_zip([("settings.json", dumps(settings))]))
    (HERE / "not-a-backup.echoleaf-backup").write_bytes(b"this is not a zip file\n")

    # Unsafe archives, each valid apart from one entry.
    D, S = zipfile.ZIP_DEFLATED, zipfile.ZIP_STORED
    ok = ("manifest.json", dumps(empty), None, D)
    bad = {
        "refused-dotdot": [ok, ("../escape.txt", b"x", None, D)],
        "refused-absolute": [ok, ("/abs/escape.txt", b"x", None, D)],
        "refused-backslash": [ok, ("library\\escape.txt", b"x", None, D)],
        "refused-drive": [ok, ("C:escape.txt", b"x", None, D)],
        "refused-symlink": [ok, ("library/link", b"../../outside", 0o120777 << 16, S)],
        "refused-duplicate-case": [ok, ("notes/A.txt", b"1", None, D), ("notes/a.txt", b"2", None, D)],
    }
    for name, entries in bad.items():
        (HERE / f"{name}.echoleaf-backup").write_bytes(make_zip_raw(entries))
    # A size lie: the central directory and local header declare fewer bytes than the stream holds.
    body = dumps(dict(empty, padding="x" * 400))
    lie = bytearray(make_zip_raw([("manifest.json", body, None, D)]))
    declared = struct.pack("<I", len(body) - 100)
    for sig, off in ((b"PK\x03\x04", 22), (b"PK\x01\x02", 24)):
        i = lie.index(sig)
        lie[i + off:i + off + 4] = declared
    (HERE / "refused-size-lie.echoleaf-backup").write_bytes(bytes(lie))

    refusal_text = "This is not a valid Echoleaf backup."
    expected = {
        "data-only.echoleaf-backup": {
            "formatVersion": 1, "platform": "ios", "contents": "data", "settingsIncluded": True,
            "books": [
                {"title": "Fixture", "wordListSha256": book1["fingerprint"]["wordListSha256"], "annotations": 4,
                 "hasSync": True, "syncFileSha256": sha256(sync_file), "placePercent": 33},
                {"title": "Fixture Two", "wordListSha256": book2["fingerprint"]["wordListSha256"],
                 "annotations": 1, "hasSync": False, "placePercent": percent(4, seg2)},
            ],
            "customColorsString": custom,
            "customColorsParsesAs": {"page": "F4EFE6", "text": "1F1A14", "accent": "B05A2A",
                                     "bookmarkTip": "leaf", "bookmarkColor": "accent", "bookmarkFinish": "gilt"},
        },
        "with-files.echoleaf-backup": {
            "formatVersion": 1, "platform": "android", "contents": "data+files", "settingsIncluded": False,
            "books": [{"title": "Tiny Files Book", "wordListSha256": word_list_sha256(ch),
                       "ebookFileSha256": sha256(epub), "audioSha256": original_digest,
                       "storedAudioSha256": sha256(wav), "annotations": 1, "hasSync": False,
                       "placePercent": percent(3, ch), "coverFormat": "png",
                       "convertedSource": state3["convertedSource"]}],
            "note": "wordListSha256 is what the Swift and Dart importers produce from files/<key>/book.epub "
                    "(segment ids chapter-1_0 and chapter-2_0). The audio is declared as converted from tiny.ogg.",
        },
        "edge-cases.echoleaf-backup": {
            "formatVersion": 1,
            "books": [
                {"title": "Edge A", "annotationsRestored": 1, "annotationsSkipped": 1, "result": "restored"},
                {"title": "Edge B", "result": "skipped: state.json missing"},
            ],
            "note": "the unknown keys in the entry, the state and the annotation item are ignored without error",
        },
        "newer-format.echoleaf-backup": {
            "refusal": "This backup was made by a newer Echoleaf. Update the app to restore it."},
    }
    for name in ("bad-format-value", "bad-version-zero", "bad-version-float", "no-manifest", "not-a-backup",
                 "refused-dotdot", "refused-absolute", "refused-backslash", "refused-drive", "refused-symlink",
                 "refused-duplicate-case", "refused-size-lie"):
        expected[f"{name}.echoleaf-backup"] = {"refusal": refusal_text, "nothingWritten": True}
    (HERE / "expected.json").write_bytes(dumps(expected))

    (HERE / "pending-sample.json").write_bytes(dumps({
        "pendingVersion": 1, "receivedAt": "2026-12-12T10:05:00.000Z", "backupCreatedAt": "2026-12-12T10:00:00.000Z",
        "stage": "waitingForEbook", "bookId": None, "title": "Fixture Two",
        "fingerprint": {"wordListSha256": book2["fingerprint"]["wordListSha256"],
                        "ebookFileSha256": book2["fingerprint"]["ebookFileSha256"]},
        "placesChoice": "keepMine", "reason": None,
    }))

    T0, T1, T2 = "2026-12-01T10:00:00.000Z", "2026-12-02T10:00:00.000Z", "2026-12-03T10:00:00.000Z"
    ann = lambda **k: dict({"kind": "note", "color": "amber", "note": "n", "anchor": "chapter-1/0/5-9",
                            "createdAt": T0}, **k)
    merge_cases = {
        "about": "Shared merge vectors. 'anchor' is shorthand for segmentId/paragraphIndex/quoteStart-quoteEnd. "
                 "Each case: local state, incoming state, expected local state after the merge. Annotations are "
                 "compared as sets keyed by id. Places use book-global word indexes and a book of 100 words.",
        "annotations": [
            {"id": "m2-newer-incoming-updates-fields",
             "local": [ann(id="a", note="old", updatedAt=T1)],
             "incoming": [ann(id="a", note="new", color="rose", anchor="chapter-1_0/3/0-4", updatedAt=T2)],
             "expect": [ann(id="a", note="new", color="rose", updatedAt=T2)], "anchorStaysLocal": True},
            {"id": "m2-older-incoming-ignored",
             "local": [ann(id="a", note="mine", updatedAt=T2)],
             "incoming": [ann(id="a", note="theirs", updatedAt=T1)], "expect": [ann(id="a", note="mine", updatedAt=T2)]},
            {"id": "m2-equal-timestamps-local-stays",
             "local": [ann(id="a", note="mine", updatedAt=T1)],
             "incoming": [ann(id="a", note="theirs", updatedAt=T1)], "expect": [ann(id="a", note="mine", updatedAt=T1)]},
            {"id": "m2-incoming-without-updatedAt-uses-createdAt",
             "local": [ann(id="a", note="mine", createdAt=T0)],
             "incoming": [ann(id="a", note="theirs", createdAt=T2)], "expect": [ann(id="a", note="theirs", createdAt=T0, updatedAt=T2)]},
            {"id": "m2-no-timestamps-differ-local-stays",
             "local": [ann(id="a", note="mine")], "incoming": [ann(id="a", note="theirs")],
             "expect": [ann(id="a", note="mine")]},
            {"id": "m1-new-id-added",
             "local": [ann(id="a")], "incoming": [ann(id="b", anchor="chapter-1/2/0-3")],
             "expect": [ann(id="a"), ann(id="b", anchor="chapter-1/2/0-3")]},
            {"id": "m1-content-duplicate-with-other-id-not-added",
             "local": [ann(id="a")], "incoming": [ann(id="zzz")], "expect": [ann(id="a")]},
            {"id": "m3-local-only-kept",
             "local": [ann(id="a"), ann(id="only-here", anchor="chapter-2/0/0-3")], "incoming": [ann(id="a")],
             "expect": [ann(id="a"), ann(id="only-here", anchor="chapter-2/0/0-3")]},
        ],
        "places": [
            {"id": "p0-file-hash-only-skips", "sameWordList": False,
             "local": None, "incoming": {"wordIndex": 40, "updatedAt": T2}, "choice": "useBackup", "expect": None},
            {"id": "p1-no-local-place-takes-backup-with-its-timestamp", "sameWordList": True,
             "local": None, "incoming": {"wordIndex": 40, "updatedAt": T2}, "choice": "keepMine",
             "expect": {"wordIndex": 40, "updatedAt": T2}},
            {"id": "p1-index-zero-counts-as-none", "sameWordList": True,
             "local": {"wordIndex": 0, "audioSeconds": 0, "updatedAt": T1},
             "incoming": {"wordIndex": 40, "updatedAt": T2}, "choice": "keepMine",
             "expect": {"wordIndex": 40, "updatedAt": T2}},
            {"id": "p2-differ-keepMine", "sameWordList": True,
             "local": {"wordIndex": 10, "updatedAt": T1}, "incoming": {"wordIndex": 40, "updatedAt": T2},
             "choice": "keepMine", "expect": {"wordIndex": 10, "updatedAt": T1}, "choiceShown": True},
            {"id": "p2-differ-useBackup", "sameWordList": True,
             "local": {"wordIndex": 10, "updatedAt": T1}, "incoming": {"wordIndex": 40, "updatedAt": T2},
             "choice": "useBackup", "expect": {"wordIndex": 40, "updatedAt": T2}, "choiceShown": True},
            {"id": "p3-equal-nothing", "sameWordList": True,
             "local": {"wordIndex": 40, "updatedAt": T1}, "incoming": {"wordIndex": 40, "updatedAt": T2},
             "choice": "useBackup", "expect": {"wordIndex": 40, "updatedAt": T1}, "choiceShown": False},
        ],
        "sync": [
            {"id": "s3-local-alignment-kept", "localAlignment": True, "audioVerifies": True, "cacheHasEntry": False,
             "expect": {"alignment": "local", "cacheWritten": True, "summary": "kept this device's sync"}},
            {"id": "s3-cache-entry-not-overwritten", "localAlignment": True, "audioVerifies": True, "cacheHasEntry": True,
             "expect": {"alignment": "local", "cacheWritten": False, "summary": "kept this device's sync"}},
            {"id": "s1-no-local-alignment-applies", "localAlignment": False, "audioVerifies": True, "cacheHasEntry": False,
             "expect": {"alignment": "backup", "cacheWritten": True}},
            {"id": "s2-no-audio-waits", "localAlignment": False, "hasAudio": False,
             "expect": {"pending": {"stage": "waitingForAudio", "bookId": "<local id>"}}},
            {"id": "s2-audio-does-not-verify-waits", "localAlignment": False, "hasAudio": True, "audioVerifies": False,
             "expect": {"pending": {"stage": "waitingForAudio", "bookId": "<local id>"}, "message": "waiting for the matching audio"}},
        ],
        "matching": [
            {"id": "file-hash-equal", "local": [{"title": "Other title", "ebookFileSha256": "H1", "wordList": "W9"}],
             "backup": {"title": "Fixture", "ebookFileSha256": "H1", "wordList": "W1"}, "expect": "match"},
            {"id": "word-list-equal-title-equal", "local": [{"title": "  FIXTURE ", "author": "test author", "wordList": "W1"}],
             "backup": {"title": "Fixture", "author": "Test Author", "wordList": "W1"}, "expect": "match"},
            {"id": "word-list-equal-title-differs-no-match-in-summary", "local": [{"title": "Renamed", "author": "Test Author", "wordList": "W1"}],
             "backup": {"title": "Fixture", "author": "Test Author", "wordList": "W1"}, "expect": "no match"},
            {"id": "file-hash-only-skips-place", "local": [{"ebookFileSha256": "H1", "wordList": "W9"}],
             "backup": {"ebookFileSha256": "H1", "wordList": "W1"}, "expect": "match, place and sync skipped, annotations merged"},
            {"id": "several-local-most-recent-wins",
             "local": [{"id": "x", "ebookFileSha256": "H1", "lastRead": T1, "addedAt": T0},
                       {"id": "y", "ebookFileSha256": "H1", "lastRead": T2, "addedAt": T1}],
             "backup": {"ebookFileSha256": "H1"}, "expect": "y"},
        ],
    }
    merge_cases["matching"] += [
        {"id": "scenario-a-file-hash-hit-and-more-recent-wordlist-hit",
         "local": [{"id": "L1", "ebookFileSha256": "H1", "wordList": "W9", "lastRead": T0, "addedAt": T0},
                   {"id": "L2", "title": "Fixture", "author": "Test Author", "ebookFileSha256": "H5", "wordList": "W1",
                    "lastRead": T2, "addedAt": T1}],
         "backup": {"title": "Fixture", "author": "Test Author", "ebookFileSha256": "H1", "wordList": "W1"}, "expect": "L2"},
        {"id": "scenario-b-two-backup-books-one-local",
         "local": [{"id": "L1", "title": "Fixture", "author": "Test Author", "ebookFileSha256": "H1", "wordList": "W1"}],
         "backupBooks": [{"title": "Fixture", "author": "Test Author", "ebookFileSha256": "H1", "wordList": "W1"},
                         {"title": "Fixture", "author": "Test Author", "ebookFileSha256": "H2", "wordList": "W1"}],
         "expect": "both merge into L1 in manifest order, nothing imported again"},
        {"id": "tie-same-lastRead-earliest-addedAt",
         "local": [{"id": "x", "ebookFileSha256": "H1", "lastRead": T1, "addedAt": T1},
                   {"id": "y", "ebookFileSha256": "H1", "lastRead": T1, "addedAt": T0}],
         "backup": {"ebookFileSha256": "H1"}, "expect": "y"},
        {"id": "calibre-converted-pdf-matches-by-source-hash",
         "local": [{"id": "P", "ebookFileSha256": "Hconverted", "ebookSourceSha256": "Hpdf", "wordList": "Wlocal"}],
         "backup": {"ebookFileSha256": "Hpdf", "wordList": "Wapple"},
         "expect": "match, place and sync skipped, annotations merged"},
    ]
    merge_cases["annotations"].append(
        {"id": "m2-equal-fields-newer-time-adopts-updatedAt",
         "local": [ann(id="a", note="same", updatedAt=T1)], "incoming": [ann(id="a", note="same", updatedAt=T2)],
         "expect": [ann(id="a", note="same", updatedAt=T2)]})
    (HERE / "merge-cases.json").write_bytes(dumps(merge_cases))

    v = settings["values"]
    applied = {
        "about": "Restoring settings.json of data-only.echoleaf-backup (platform ios). Raw keys each platform must end with, "
                 "and what it keeps for the next backup. deviceValueAtRestore is the device's own value at restore time.",
        "appliedOnApple": {
            "inkandecho.theme": "readingTheme", "inkandecho.reader.theme": "custom",
            "inkandecho.reader.customColors": custom, "inkandecho.reader.font": "newYork",
            "inkandecho.reader.size": 20, "inkandecho.reader.lineSpacing": 1.7, "inkandecho.reader.margins": "wide",
            "inkandecho.reader.twoPages": "Auto", "inkandecho.reader.justify": True, "inkandecho.reader.indent": False,
            "inkandecho.reader.dropCap": True, "inkandecho.paginated": True, "inkandecho.readAlongMode": "word",
            "inkandecho.alignmentChoice": "normal", "inkandecho.playbackRate": 1.25,
            "inkandecho.defaultHighlightColor": "sage", "inkandecho.librarySort": "title",
            "inkandecho.backgroundAudio": True,
        },
        "keptOnApple": {"values": {"reader.futureKnob": {"value": v["reader.futureKnob"]}},
                        "platform": {"flutter": {"inkandecho.pageTurnMode": "slide"}}},
        "appliedOnFlutter": {
            "inkandecho.theme": "reading", "inkandecho.reader.theme": "custom",
            "inkandecho.reader.customColors": custom,
            "inkandecho.reader.size": 20, "inkandecho.reader.lineSpacing": 1.7, "inkandecho.reader.margins": "wide",
            "inkandecho.reader.twoPages": "auto", "inkandecho.reader.justify": True, "inkandecho.reader.indent": False,
            "inkandecho.reader.dropCap": True, "inkandecho.reader.scroll": False, "inkandecho.readAlongMode": "word",
            "inkandecho.alignmentChoice": "normal", "inkandecho.playbackRate": 1.25,
            "inkandecho.defaultHighlightColor": "sage", "inkandecho.pageTurnMode": "slide",
        },
        "keptOnFlutter": {"values": {"reader.font": {"value": "newYork", "deviceValueAtRestore": "<this device's font>"},
                                     "reader.futureKnob": {"value": v["reader.futureKnob"]}},
                          "platform": {"apple": {"inkandecho.librarySort": "title", "inkandecho.backgroundAudio": True}}},
        "nextBackupFromFlutter": "reader.font is newYork while the device font is unchanged since the restore, "
                                 "otherwise the device's font. reader.futureKnob and the apple section are written as stored.",
    }
    (HERE / "applied-settings.json").write_bytes(dumps(applied))
    print("wrote fixtures to", HERE)


if __name__ == "__main__":
    sys.exit(main())
