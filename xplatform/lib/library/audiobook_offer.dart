import 'package:shared_preferences/shared_preferences.dart';

/// Set once the reader has asked "Add the audiobook for this book?" after an
/// import (brief 40 C7). The same key as Apple's
/// `ReaderAudioRequest.offeredKey(for:)`; removed with the book.
String audiobookOfferedPrefKey(String bookId) =>
    'inkandecho.offeredAudiobookAfterImport.$bookId';

/// Forgets the after-import question for a removed book.
Future<void> forgetAudiobookOffer(String bookId) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(audiobookOfferedPrefKey(bookId));
  } catch (_) {
    // Preferences unavailable: nothing to forget.
  }
}
