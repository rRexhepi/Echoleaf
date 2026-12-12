#!/usr/bin/env python3
"""Regenerates the shared library-backup fixtures (brief 41). Deterministic.

Run from anywhere:  python3 -I make_fixtures.py
Writes next to this script. Needs only the standard library.
"""
import hashlib
import io
import json
import struct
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

    # Book one: the existing per-book sync fixture, byte for byte.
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
        "convertedSource": None, "audioOriginalName": "Fixture.m4b",
    }

    # Book two: ebook only, no audio, no sync file.
    seg2 = [("chapter-1", "Some years ago never mind how long precisely."), ("chapter-2", "Having little money in my purse.")]
    key2 = "00000000-0000-4000-8000-0000000000b2"
    book2 = {
        "key": key2, "title": "Fixture Two", "author": "Test Author",
        "addedAt": "2026-12-02T09:00:00.000Z", "lastReadAt": None,
        "fingerprint": {"wordListSha256": word_list_sha256(seg2),
                        "ebookFileSha256": sha256(b"fixture-two-ebook-placeholder")},
        "ebook": {"extension": "epub"}, "audio": None, "hasSync": False,
    }
    state2 = {
        "stateVersion": 1,
        "annotations": [{
            "id": "FIXTURE2-NOTE-0001", "kind": "note", "color": "amber", "note": "second book note",
            "quote": "Some years ago", "segmentId": "chapter-1", "paragraphIndex": 0,
            "quoteStart": 0, "quoteEnd": 14, "createdAt": "2026-12-08T10:00:00.000Z",
            "updatedAt": "2026-12-09T11:30:00.000Z",
        }],
        "place": {"wordIndex": 4, "audioSeconds": None, "percent": 36, "updatedAt": "2026-12-09T11:30:00.000Z"},
        "chapters": None, "convertedSource": None, "audioOriginalName": None,
    }

    settings = {
        "settingsVersion": 1,
        "values": {
            "appearance.mode": "reading", "reader.theme": "custom",
            "reader.customColors": "F4EFE6:1F1A14:B05A2A/forked/accent/silk/futurefield",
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
        "libraryName": None, "contents": "data", "settingsIncluded": True,
        "sizes": {"dataBytes": len(sync_file), "filesBytes": 0},
        "books": [book1, book2], "collections": [],
        "futureTopLevel": {"kept": True},
    }
    (HERE / "data-only.echoleaf-backup").write_bytes(make_zip([
        ("manifest.json", dumps(manifest)), ("settings.json", dumps(settings)),
        (f"library/{key1}/state.json", dumps(state1)), (f"library/{key1}/sync.inkecho-sync.json", sync_file),
        (f"library/{key2}/state.json", dumps(state2)),
        ("notes/readme.txt", b"unknown entries are ignored but allowed\n"),
    ]))

    # With files: a tiny epub and a tiny wav, platform android.
    ch = [("chapter-1", "The quick brown fox jumps over the lazy dog."), ("chapter-2", "Pack my box with five dozen liquor jugs.")]
    epub = tiny_epub("Tiny Files Book", ch)
    # The importers name segments <idref>_<fragment> when the nav lists a chapter
    # (here "_0"). Confirmed against the Dart importer; the hash uses those ids.
    ch = [(f"{i}_0", t) for i, t in ch]
    wav = silent_wav()
    key3 = "00000000-0000-4000-8000-0000000000c3"
    book3 = {
        "key": key3, "title": "Tiny Files Book", "author": "Test Author",
        "addedAt": "2026-12-03T09:00:00.000Z", "lastReadAt": None,
        "fingerprint": {"wordListSha256": word_list_sha256(ch), "ebookFileSha256": sha256(epub)},
        "ebook": {"extension": "epub"},
        "audio": {"sha256": sha256(wav), "durationSeconds": 1.0, "originalFileName": "tiny.wav",
                  "partsSha256": None, "extension": "wav"},
        "hasSync": False,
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
        "place": {"wordIndex": 3, "audioSeconds": 0.4, "percent": 33, "updatedAt": "2026-12-10T10:05:00.000Z"},
        "chapters": None, "convertedSource": None, "audioOriginalName": "tiny.wav",
    }
    manifest3 = {
        "format": "echoleaf-library-backup", "formatVersion": 1, "createdAt": "2026-12-12T10:30:00.000Z",
        "app": {"platform": "android", "version": "0.9.0"}, "libraryName": None, "contents": "data+files",
        "settingsIncluded": False,
        "sizes": {"dataBytes": len(dumps(state3)), "filesBytes": len(epub) + len(wav)},
        "books": [book3], "collections": [],
    }
    (HERE / "with-files.echoleaf-backup").write_bytes(make_zip([
        ("manifest.json", dumps(manifest3)), (f"library/{key3}/state.json", dumps(state3)),
        (f"files/{key3}/book.epub", epub), (f"files/{key3}/audio.wav", wav),
    ], stored=(f"files/{key3}/book.epub", f"files/{key3}/audio.wav")))

    # Negative fixtures.
    newer = dict(manifest, formatVersion=2, books=[])
    (HERE / "newer-format.echoleaf-backup").write_bytes(make_zip([("manifest.json", dumps(newer))]))
    empty = dict(manifest, books=[], settingsIncluded=False)
    (HERE / "zip-slip.echoleaf-backup").write_bytes(make_zip([
        ("manifest.json", dumps(empty)), ("../escape.txt", b"must never be written\n")]))
    (HERE / "no-manifest.echoleaf-backup").write_bytes(make_zip([("settings.json", dumps(settings))]))
    (HERE / "not-a-backup.echoleaf-backup").write_bytes(b"this is not a zip file\n")

    expected = {
        "data-only.echoleaf-backup": {
            "formatVersion": 1, "platform": "ios", "contents": "data", "settingsIncluded": True,
            "books": [
                {"title": "Fixture", "wordListSha256": book1["fingerprint"]["wordListSha256"], "annotations": 4,
                 "hasSync": True, "syncFileSha256": sha256(sync_file), "placePercent": 33},
                {"title": "Fixture Two", "wordListSha256": book2["fingerprint"]["wordListSha256"],
                 "annotations": 1, "hasSync": False, "placePercent": 36},
            ],
            "keptWhenRestoredOnFlutter": ["reader.futureKnob", "platform.apple", "reader.font=newYork"],
            "customColorsRoundTrip": settings["values"]["reader.customColors"],
        },
        "with-files.echoleaf-backup": {
            "formatVersion": 1, "platform": "android", "contents": "data+files", "settingsIncluded": False,
            "books": [{"title": "Tiny Files Book", "wordListSha256": word_list_sha256(ch),
                       "ebookFileSha256": sha256(epub), "audioSha256": sha256(wav), "annotations": 1,
                       "hasSync": False, "placePercent": 33}],
            "note": "wordListSha256 is what the Dart EPUBImporter produces from files/<key>/book.epub (segment ids "
                    "chapter-1_0 and chapter-2_0). Each half asserts its own importer gives the same hash.",
        },
        "newer-format.echoleaf-backup": {
            "refusal": "This backup was made by a newer Echoleaf. Update the app to restore it."},
        "zip-slip.echoleaf-backup": {"refusal": "refused, nothing written outside the restore folder"},
        "no-manifest.echoleaf-backup": {"refusal": "This is not a valid Echoleaf backup."},
        "not-a-backup.echoleaf-backup": {"refusal": "This is not a valid Echoleaf backup."},
    }
    (HERE / "expected.json").write_bytes(dumps(expected))
    print("wrote fixtures to", HERE)


if __name__ == "__main__":
    sys.exit(main())
