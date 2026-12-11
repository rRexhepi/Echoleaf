import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../theme.dart';
import '../widgets/app_header.dart';
import '../widgets/app_scaffold.dart';

/// The shared help text (brief 40 C11), copied word for word from
/// `.claude/brief40/shared/help.md`'s page text. Its Format section defines
/// the platform tags this file filters by.
const kHowToUseEcholeafAsset = 'assets/help/how-to-use-echoleaf.md';
const kHowToUseEcholeafTitle = 'How to Use Echoleaf';

/// The Flutter platforms the help text can be filtered for.
enum HelpPlatform {
  android({'Android', 'flutter', 'touch'}),
  windows({'Windows', 'flutter', 'desktop', 'computer'}),
  linux({'Linux', 'flutter', 'desktop', 'computer'});

  const HelpPlatform(this.tags);

  /// Every tag that includes this platform.
  final Set<String> tags;

  static HelpPlatform get current {
    if (Platform.isAndroid) return android;
    if (Platform.isWindows) return windows;
    return linux;
  }
}

enum HelpBlockKind { title, heading, subheading, paragraph, bullet }

@immutable
class HelpBlock {
  final HelpBlockKind kind;
  final String text;
  const HelpBlock(this.kind, this.text);

  @override
  bool operator ==(Object other) =>
      other is HelpBlock && other.kind == kind && other.text == text;

  @override
  int get hashCode => Object.hash(kind, text);

  @override
  String toString() => '${kind.name}: $text';
}

final _comment = RegExp(r'<!--.*?-->');
final _heading = RegExp(r'^(#{1,3}) (.*)$');
final _tags = RegExp(r'^((?:\[[A-Za-z]+\])+)\s*');
final _tag = RegExp(r'\[([A-Za-z]+)\]');

/// Splits leading `[tag]`s off [text]. Returns null tags when there are none.
(Set<String>?, String) _splitTags(String text) {
  final match = _tags.firstMatch(text);
  if (match == null) return (null, text);
  final tags = {
    for (final t in _tag.allMatches(match.group(1)!)) t.group(1)!,
  };
  return (tags, text.substring(match.end));
}

/// The help page as [platform] shows it: untagged lines, and lines with a tag
/// that includes the platform. A heading's tags cover everything up to the
/// next heading of the same or a higher level, and a heading left with no
/// lines under it is dropped. Tags and `<!-- -->` notes are removed.
List<HelpBlock> filterHelpText(String source, HelpPlatform platform) {
  final shown = <(int level, HelpBlock block)>[];
  // Visibility of the enclosing headings, innermost last.
  final scopes = <(int level, bool visible)>[];

  bool includes(Set<String>? tags) =>
      tags == null || tags.any(platform.tags.contains);

  for (final raw in source.split('\n')) {
    final line = raw.replaceAll(_comment, '').trimRight();
    if (line.trim().isEmpty) continue;
    final heading = _heading.firstMatch(line);
    if (heading != null) {
      final level = heading.group(1)!.length;
      final (tags, text) = _splitTags(heading.group(2)!);
      scopes.removeWhere((s) => s.$1 >= level);
      final parentVisible = scopes.every((s) => s.$2);
      final visible = parentVisible && includes(tags);
      scopes.add((level, visible));
      if (!visible) continue;
      final kind = switch (level) {
        1 => HelpBlockKind.title,
        2 => HelpBlockKind.heading,
        _ => HelpBlockKind.subheading,
      };
      shown.add((level, HelpBlock(kind, text.trim())));
      continue;
    }
    if (!scopes.every((s) => s.$2)) continue;
    var (tags, text) = _splitTags(line);
    var kind = HelpBlockKind.paragraph;
    if (text.startsWith('- ')) {
      kind = HelpBlockKind.bullet;
      final (itemTags, itemText) = _splitTags(text.substring(2));
      if (itemTags != null) tags = {...?tags, ...itemTags};
      text = itemText;
    }
    if (!includes(tags)) continue;
    shown.add((0, HelpBlock(kind, text.trim())));
  }

  // Drop headings with no lines before the next heading of their level or
  // higher.
  final result = <HelpBlock>[];
  for (var i = 0; i < shown.length; i++) {
    final (level, block) = shown[i];
    if (level > 0) {
      var hasLines = false;
      for (var j = i + 1; j < shown.length; j++) {
        final nextLevel = shown[j].$1;
        if (nextLevel == 0) {
          hasLines = true;
          break;
        }
        if (nextLevel <= level) break;
      }
      if (!hasLines) continue;
    }
    result.add(block);
  }
  return result;
}

/// Settings › Support › How to Use Echoleaf: one scrolling page whose text
/// is true for the running platform.
class HowToUseEcholeafScreen extends StatefulWidget {
  final HelpPlatform? platformOverride;
  final AssetBundle? bundle;

  const HowToUseEcholeafScreen({
    super.key,
    this.platformOverride,
    this.bundle,
  });

  @override
  State<HowToUseEcholeafScreen> createState() =>
      _HowToUseEcholeafScreenState();
}

class _HowToUseEcholeafScreenState extends State<HowToUseEcholeafScreen> {
  late final Future<List<HelpBlock>> _blocks = (widget.bundle ?? rootBundle)
      .loadString(kHowToUseEcholeafAsset)
      .then(
        (text) => filterHelpText(
          text,
          widget.platformOverride ?? HelpPlatform.current,
        ),
      );

  @override
  Widget build(BuildContext context) {
    return AppScaffold(
      header: AppHeader(
        title: kHowToUseEcholeafTitle,
        leading: AppHeaderAction(
          icon: Icons.chevron_left,
          onTap: () => Navigator.of(context).pop(),
          tooltip: 'Back',
        ),
      ),
      body: FutureBuilder<List<HelpBlock>>(
        future: _blocks,
        builder: (context, snapshot) {
          final blocks = snapshot.data;
          if (blocks == null) {
            return const Center(child: CircularProgressIndicator());
          }
          final bottomInset = MediaQuery.paddingOf(context).bottom;
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                key: const ValueKey<String>('help_page_list'),
                padding: EdgeInsets.fromLTRB(20, 12, 20, 24 + bottomInset),
                children: [
                  for (final block in blocks)
                    // The header already names the page.
                    if (block.kind != HelpBlockKind.title)
                      _HelpBlockView(block: block),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _HelpBlockView extends StatelessWidget {
  final HelpBlock block;
  const _HelpBlockView({required this.block});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final body = TextStyle(color: colors.ink, fontSize: 15, height: 1.45);
    switch (block.kind) {
      case HelpBlockKind.title:
      case HelpBlockKind.heading:
        return Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 6),
          child: Semantics(
            header: true,
            child: Text(
              block.text,
              style: TextStyle(
                color: colors.ink,
                fontSize: 19,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
      case HelpBlockKind.subheading:
        return Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child: Semantics(
            header: true,
            child: Text(
              block.text,
              style: TextStyle(
                color: colors.inkSoft,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
      case HelpBlockKind.paragraph:
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(block.text, style: body),
        );
      case HelpBlockKind.bullet:
        return Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(child: Text('•  ', style: body)),
              Expanded(child: Text(block.text, style: body)),
            ],
          ),
        );
    }
  }
}
