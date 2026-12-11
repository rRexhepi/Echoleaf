import '../annotations/annotation_types.dart';
import 'paginator.dart';

typedef ReaderBookmarkLocator = ({String segmentId, int paragraphIndex});

/// The first locator is the add target. Every locator counts when removing.
/// Pass the visible leaves in reading order, including both on a spread.
List<ReaderBookmarkLocator> pageBookmarkLocators(
  Iterable<({String segmentId, ReaderPage page})> leaves,
) {
  ReaderBookmarkLocator? top;
  final starts = <ReaderBookmarkLocator>[];
  for (final leaf in leaves) {
    for (final chunk in leaf.page.items) {
      if (chunk.wordCount == 0) continue;
      final locator = (
        segmentId: leaf.segmentId,
        paragraphIndex: chunk.paragraphIndex,
      );
      top ??= locator;
      if (chunk.chunkWordOffset == 0) starts.add(locator);
    }
  }
  return starts.isNotEmpty ? starts : [?top];
}

/// In scroll mode only paragraph starts inside the viewport count, falling
/// back to the paragraph crossing the top when no start is visible.
List<ReaderBookmarkLocator> scrollBookmarkLocators({
  required String segmentId,
  required Iterable<({int paragraphIndex, double top, double bottom})>
  paragraphs,
  required double viewportHeight,
}) {
  if (viewportHeight <= 0) return const [];
  int? crossing;
  final starts = <int>[];
  for (final row in paragraphs) {
    if (!(row.bottom > 0 && row.top < viewportHeight)) continue;
    if (row.top >= 0) {
      starts.add(row.paragraphIndex);
    } else if (crossing == null || row.paragraphIndex > crossing) {
      crossing = row.paragraphIndex;
    }
  }
  if (starts.isEmpty && crossing != null) starts.add(crossing);
  starts.sort();
  return [
    for (final index in starts) (segmentId: segmentId, paragraphIndex: index),
  ];
}

bool bookmarkCountsOnPage(
  Annotation annotation,
  Iterable<ReaderBookmarkLocator> locators,
) =>
    annotation.kind == AnnotationKind.bookmark &&
    locators.contains((
      segmentId: annotation.segmentId,
      paragraphIndex: annotation.paragraphIndex,
    ));
