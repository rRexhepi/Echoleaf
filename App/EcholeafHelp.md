# How to Use Echoleaf

Echoleaf plays your audiobook and highlights the words in your ebook as they are read.

## Show and hide the controls

The controls at the top and bottom of the page show each time you open a book. <!-- C1 -->
[touch] Tap the middle of the page to hide them, and tap it again to bring them back.
[computer] Click the middle of the page to hide them, and click it again to bring them back.
They also hide on the first page turn, including a turn made by read-along, and in scrolling mode once you scroll a quarter of the screen. <!-- C1 -->
[macOS] You can also press Esc, or choose View › Show/Hide Reader Controls (⇧⌘R).
[iOS][iPadOS] With a keyboard, Esc shows or hides them too.
[apple] With VoiceOver or Switch Control on, the controls show by themselves.
[iOS][iPadOS] In page mode, swipe to turn the page.
[Android] In page mode, swipe to turn the page.
[desktop] In page mode, you can also swipe to turn the page after turning on Swipe to turn page in Settings.
[computer] In page mode, the arrow keys turn the page.

## Highlight, note or bookmark a paragraph

[touch] Press and hold a paragraph to open its menu.
[macOS] Right-click a paragraph, or point at it and click the ⋯ that appears beside it.
[desktop] Right-click a paragraph, or point at it and click the ⋯ that appears beside it.
The menu holds, in this order: <!-- C2 -->
- Play from Here, when the book has an audiobook: starts it at this paragraph once the audio is synced. <!-- C2 -->
- Highlight: pick a color. On a highlighted paragraph it also holds Remove Highlight. <!-- C2 -->
- Add Note…: write a note on the paragraph. <!-- C2 -->
- Bookmark, or Remove Bookmark when the paragraph has one. <!-- C2 C3 -->
- Copy Paragraph. <!-- C2 -->
[apple] To highlight only a few words, select them, then choose Highlight Selection.
[desktop] To mark only a few words, drag over them with the mouse. A menu with Highlight, Add Note… and Copy opens when you let go. Right-click the selection to open it again. <!-- C4 -->

## Bookmark a page

[touch] Tap the bookmark button at the top of the page. Tap it again to remove the bookmark.
[computer] Click the bookmark button at the top of the page. Click it again to remove the bookmark.
The button is filled in when the page has a bookmark. It is dimmed on a page that cannot be bookmarked, such as the cover.
[macOS] Press ⌘D to bookmark the page, or to remove its bookmark. <!-- C5 -->
[iPadOS] With a keyboard, press ⌘D to bookmark the page, or to remove its bookmark. <!-- C5 -->
[desktop] Press Ctrl+B to bookmark the page, or to remove its bookmark. <!-- C5 -->
To see every bookmark, highlight and note in the book, open the ⋯ menu at the top of the page and choose All annotations.
[apple] Contents, the list button at the top, also has Bookmarks, Highlights and Notes tabs.
[flutter] When the reader shows a side panel, it also has Bookmarks and Notes tabs. Highlights are listed under Bookmarks, each marked by its icon. <!-- C6 -->
[macOS] Press ⌥⌘B to show your bookmarks. <!-- C5 -->
[iPadOS] With a keyboard, press ⌥⌘B to show your bookmarks. <!-- C5 -->
[desktop] Press Ctrl+Shift+B to show your bookmarks. <!-- C5 -->

## Add an audiobook and read along

Read-along needs an audiobook of the same book. Bring your own file.
When you import an ebook on its own, Echoleaf asks once "Add the audiobook for this book?" Choose File picks it now. Later does not ask again for that book, and you can add it any time. <!-- C7 -->
[touch] To add it later, press and hold the book in your library and choose Add Audiobook…. <!-- C7 -->
[macOS] To add it later, right-click the book in your library and choose Add Audiobook…. <!-- C7 -->
[desktop] To add it later, click ⋯ on the book in your library, or right-click it, and choose Add Audiobook…. <!-- C7 -->
You can also open the book and choose Attach… where it says "No audiobook attached".
[macOS] Or choose File › Attach Audiobook….
Read-along then needs a one-time sync of the audio to the text.
[apple] Echoleaf offers to start it when you attach the audiobook: choose Start syncing. You can also start it from the ⋯ menu with Align audio.
[iOS][iPadOS] On iOS and iPadOS 26 or later, it can keep going when you leave Echoleaf, with its progress shown by the system. On earlier versions it pauses soon after you leave. If the system pauses or stops it, or Echoleaf is force quit, it continues from its last saved point when you open Echoleaf again, or after you choose Resume alignment in its progress.
[macOS] Keep Echoleaf open while it runs. If you quit, the sync stops, and Align audio starts it again from the beginning.
[flutter] Choose Align in the audio controls to start it.
[Android] If you allow its notification, it keeps going when you leave Echoleaf and shows its progress there. Without the notification, keep Echoleaf open while it runs.
[desktop] Keep Echoleaf open while it runs.
If a sync needs to download a speech model, Echoleaf tells you its size and asks first. <!-- C8 -->
When the sync is done and Read-along is set to Word or Sentence, the words are highlighted as they are read, and the page follows the narration.
[apple] The Read-along button in the audio controls switches between Word, Sentence and Off.
[flutter] The Read-along highlight button in the audio controls switches between Word, Sentence and Off.

## Speed and the sleep timer

[apple] If only the small player shows, open the full audio controls with its arrow.
The speed button shows the current speed, such as 1×. Choose from 0.5× to 2×. Echoleaf keeps your speed for next time.
[macOS] Playback › Faster and Playback › Slower change it too.
[apple] The sleep timer pauses the audiobook after 15, 30, 45 or 60 minutes. It can also stop at the end of the chapter, when the end of the current chapter is known and still ahead.
[flutter] The sleep timer pauses the audiobook after a set number of minutes. Sleep in the audio bar offers 5, 15, 30, 45 or 60 minutes. Sleep in Audio controls, in the ⋯ menu, offers 15, 30, 45 or 60.
[Android] In Android Auto, the sleep button steps through 15, 30 and 60 minutes, then turns the timer off.
The minutes count down only while the audiobook plays. When you pause, the timer waits. <!-- C13 -->
If you stay paused for 30 minutes, a timer set in minutes turns off. <!-- C13 -->
[macOS] You can also set it with Playback › Sleep Timer…, which offers the same choices.

## Back up and restore

A sync backup is a file that holds a book's read-along sync. It can also include your place and your highlights, notes and bookmarks. It does not hold the ebook or the audiobook.
To make one, open the book and choose Export sync backup in the ⋯ menu at the top of the page. It is there once the book has an audiobook and a sync.
[macOS] Or choose File › Export Sync Backup….
To restore it, for example on a new device: import the same ebook, add the same audiobook, then choose Import sync backup in the ⋯ menu at the top of the page.
[macOS] Or choose File › Import Sync Backup….
If you have not read the book on this device yet, Echoleaf opens it at the backup's place. If you have, and the backup is on another page, Echoleaf asks whether to go there or stay. <!-- C9 -->
To save only your highlights, notes and bookmarks, choose All annotations in the ⋯ menu, then Export. Import brings them back.
[apple] To import them later, export them as JSON. Markdown is for reading.
When you remove a book, Echoleaf offers to export first: a sync backup when the book has a sync, or its highlights, notes and bookmarks when it has those but no sync. <!-- C10 -->

## [computer][iOS][iPadOS] Keyboard shortcuts

### [macOS] Mac

- Right Arrow, Down Arrow or Page Down: next page, in page mode.
- Left Arrow, Up Arrow or Page Up: previous page, in page mode.
- Space: play or pause.
- Esc or ⇧⌘R: show or hide the controls.
- ⌘D: bookmark this page. <!-- C5 -->
- ⌥⌘B: show bookmarks and notes. <!-- C5 -->
- ⌘= and ⌘−: larger and smaller text.
- ⌃Return: open the menu of the paragraph in focus.
- ⌘,: Settings.

### [iOS][iPadOS] iPhone or iPad with a keyboard

- Right Arrow, Down Arrow or Page Down: next page, in page mode.
- Left Arrow, Up Arrow or Page Up: previous page, in page mode.
- Space: play or pause. In a book without an audiobook, Space turns the page in page mode.
- Esc: show or hide the controls.
[iPadOS] - ⌘D: bookmark this page. <!-- C5 -->
[iPadOS] - ⌥⌘B: show bookmarks and notes. <!-- C5 -->

### [desktop] Windows and Linux

- Right Arrow or Page Down: next page.
- Left Arrow or Page Up: previous page.
- Space: play or pause. In a book without an audiobook, Space turns the page. <!-- C5 -->
- Ctrl+B: bookmark this page. <!-- C5 -->
- Ctrl+Shift+B: show bookmarks and notes. <!-- C5 -->
- Ctrl+= and Ctrl+−: larger and smaller text. <!-- C5 -->
- Shift+F10 or the Menu key: open the menu of the paragraph in focus. Esc closes it.
