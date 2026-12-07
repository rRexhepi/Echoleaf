import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart' show AppThemeChoice, InkAndEchoApp;
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/reader/reader_theme.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/update/update_banner.dart';
import 'package:ink_and_echo/update/update_service.dart';
import 'package:ink_and_echo/widgets/app_choice_controls.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

class _LoopbackHttpOverrides extends HttpOverrides {}

class _EmptyLibraryStorage extends LibraryStorage {
  @override
  Future<List<StoredBook>> loadAll() async => const [];
}

class _FixedLibraryStorage extends LibraryStorage {
  final List<StoredBook> books;
  _FixedLibraryStorage(this.books);

  @override
  Future<List<StoredBook>> loadAll() async => books;
}

String _releaseJson({
  required String tagName,
  String? htmlUrl,
  String body = 'Release notes',
  bool draft = false,
  bool prerelease = false,
}) => jsonEncode(<String, Object?>{
  'tag_name': tagName,
  'html_url':
      htmlUrl ?? 'https://github.com/rRexhepi/echoleaf-app/releases/tag/$tagName',
  'body': body,
  'draft': draft,
  'prerelease': prerelease,
});

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Echoleaf',
      packageName: 'com.rexhep.inkandecho',
      version: '0.2.4',
      buildNumber: '15',
      buildSignature: '',
    );
  });

  group('AppSemanticVersion', () {
    test('compares semantic numbers: 0.2.10 > 0.2.9, equal, older, malformed', () {
      final v0210 = AppSemanticVersion.tryParse('v0.2.10')!;
      final v029 = AppSemanticVersion.tryParse('0.2.9')!;
      final v024 = AppSemanticVersion.tryParse('0.2.4')!;
      final v024Build = AppSemanticVersion.tryParse('0.2.4+15')!;
      final v024Upper = AppSemanticVersion.tryParse('V0.2.4')!;
      final v023 = AppSemanticVersion.tryParse('v0.2.3')!;

      expect(v0210 > v029, isTrue);
      expect(v029 < v0210, isTrue);
      expect(v024 == v024Build, isTrue);
      expect(v024 == v024Upper, isTrue);
      expect(v024.compareTo(v024Build), 0);
      expect(v023 < v024, isTrue);
      expect(v023 > v024, isFalse);
      expect(v0210.canonical, '0.2.10');
      expect(v024Build.canonical, '0.2.4');

      for (final bad in [
        null,
        '',
        '   ',
        'latest',
        'v0.2',
        'v0.2.x',
        'vv0.2.5',
        '0.2.5-beta.1',
        '0.2.5.1',
        '0.2.5+',
      ]) {
        expect(AppSemanticVersion.tryParse(bad), isNull, reason: 'bad=$bad');
      }
    });
  });

  group('QA feed guard and platform download URLs', () {
    test('allows explicit override only outside release mode', () {
      expect(
        resolveUpdateFeedUri(
          feedOverride: 'http://127.0.0.1:8765/latest',
          isReleaseMode: false,
        ).toString(),
        'http://127.0.0.1:8765/latest',
      );
      expect(
        resolveUpdateFeedUri(
          feedOverride: 'http://127.0.0.1:8765/latest',
          isReleaseMode: true,
        ).toString(),
        kGitHubLatestReleaseFeedUrl,
      );
      expect(
        resolveUpdateFeedUri(
          feedOverride: 'file:///tmp/latest.json',
          isReleaseMode: false,
        ).toString(),
        kGitHubLatestReleaseFeedUrl,
      );
      expect(
        resolveUpdateFeedUri(
          feedOverride: '',
          isReleaseMode: false,
        ).toString(),
        kGitHubLatestReleaseFeedUrl,
      );
    });

    test('anchors download URL to the current platform tab', () {
      expect(
        downloadUriForPlatform(UpdatePlatform.android).toString(),
        'https://rrexhepi.github.io/echoleaf-app/#android',
      );
      expect(
        downloadUriForPlatform(UpdatePlatform.windows).toString(),
        'https://rrexhepi.github.io/echoleaf-app/#windows',
      );
      expect(
        downloadUriForPlatform(UpdatePlatform.linux).toString(),
        'https://rrexhepi.github.io/echoleaf-app/#linux',
      );
    });

    test('default HTTP fetcher sends generic User-Agent, no query/auth/cookies, and does not follow redirects', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      String? seenUserAgent;
      String? seenQuery;
      String? seenAuth;
      String? seenCookie;
      var redirectTargetHits = 0;
      server.listen((request) {
        if (request.uri.path == '/redirect') {
          request.response
            ..statusCode = HttpStatus.found
            ..headers.set(HttpHeaders.locationHeader, '/redirect-target')
            ..close();
          return;
        }
        if (request.uri.path == '/redirect-target') {
          redirectTargetHits++;
          request.response
            ..statusCode = HttpStatus.ok
            ..write(_releaseJson(tagName: 'v0.2.9'))
            ..close();
          return;
        }
        seenUserAgent = request.headers.value(HttpHeaders.userAgentHeader);
        seenQuery = request.uri.query;
        seenAuth = request.headers.value(HttpHeaders.authorizationHeader);
        seenCookie = request.headers.value(HttpHeaders.cookieHeader);
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(_releaseJson(tagName: 'v0.2.9'))
          ..close();
      });

      final uri = Uri.parse(
        'http://${server.address.address}:${server.port}/latest',
      );
      final response = await HttpOverrides.runWithHttpOverrides(
        () => fetchUpdateFeedHttp(
          uri,
          headers: const {
            HttpHeaders.userAgentHeader: kUpdateUserAgent,
            HttpHeaders.acceptHeader: 'application/vnd.github+json',
          },
          timeout: kUpdateRequestTimeout,
        ),
        _LoopbackHttpOverrides(),
      );
      expect(response.statusCode, HttpStatus.ok);
      expect(seenUserAgent, 'Echoleaf');
      expect(seenQuery, isEmpty);
      expect(seenAuth, isNull);
      expect(seenCookie, isNull);

      final redirectUri = Uri.parse(
        'http://${server.address.address}:${server.port}/redirect',
      );
      final redirectResponse = await HttpOverrides.runWithHttpOverrides(
        () => fetchUpdateFeedHttp(
          redirectUri,
          headers: const {HttpHeaders.userAgentHeader: kUpdateUserAgent},
          timeout: kUpdateRequestTimeout,
        ),
        _LoopbackHttpOverrides(),
      );
      expect(redirectResponse.statusCode, HttpStatus.found);
      expect(redirectTargetHits, 0);
    });

    test('Windows fetcher uses SystemRoot\\System32\\curl.exe with -q first, no redirects, generic User-Agent, 10s timeout, and handles 200/302/403/429/errors/timeouts', () async {
      final calls = <(String, List<String>, Duration)>[];
      late Future<ProcessResult> Function() responder;

      UpdateController makeWindowsController() => UpdateController(
        loadAppVersion: () async => '0.2.4',
        platform: UpdatePlatform.windows,
        schedulePeriodicChecks: false,
        fetch: (uri, {required headers, required timeout}) =>
            fetchUpdateFeedPlatform(
              uri,
              headers: headers,
              timeout: timeout,
              isWindows: true,
              environment: const {'SystemRoot': r'C:\Windows'},
              processRunner: (exe, args, {required timeout}) {
                calls.add((exe, args, timeout));
                return responder();
              },
            ),
      );

      expect(
        resolveWindowsCurlExecutable(environment: const {'SystemRoot': r'D:\Win'}),
        r'D:\Win\System32\curl.exe',
      );
      expect(
        resolveWindowsCurlExecutable(environment: const {}),
        r'C:\Windows\System32\curl.exe',
      );

      final controller = makeWindowsController();
      addTearDown(controller.dispose);
      await controller.initialize();

      // 1. HTTP 200 with update available.
      responder = () async => ProcessResult(
        1,
        0,
        '${_releaseJson(tagName: 'v0.2.9')}\n200',
        '',
      );
      await controller.checkNow();
      expect(calls, hasLength(1));
      final (exe, args, timeout) = calls.single;
      expect(exe, r'C:\Windows\System32\curl.exe');
      expect(timeout, const Duration(seconds: 10));
      expect(args.first, '-q');
      expect(args, isNot(contains('-L')));
      expect(args, isNot(contains('--location')));
      expect(args, isNot(contains('--max-redirs')));
      expect(args, containsAllInOrder(['-A', 'Echoleaf']));
      expect(args, containsAllInOrder(['--max-time', '10']));
      expect(args, containsAllInOrder(['--connect-timeout', '10']));
      expect(args, containsAllInOrder(['--', kGitHubLatestReleaseFeedUrl]));
      expect(args.last, isNot(contains('?')));
      expect(controller.state, UpdateCheckState.updateAvailable);
      expect(controller.availableRelease?.version.canonical, '0.2.9');

      // 2. Redirect (302) and rate limits (403, 429) are treated as failure.
      for (final code in [302, 403, 429]) {
        responder = () async => ProcessResult(1, 0, '{"message":"limit"}\n$code', '');
        await controller.checkNow();
        expect(controller.state, UpdateCheckState.failed);
        expect(controller.statusMessage, "Couldn't check right now");
      }

      // 3. Non-zero exit code (e.g. offline/DNS) and timeout.
      responder = () async => ProcessResult(1, 28, '', 'Operation timed out');
      await controller.checkNow();
      expect(controller.state, UpdateCheckState.failed);

      responder = () async => throw TimeoutException('timed out');
      await controller.checkNow();
      expect(controller.state, UpdateCheckState.failed);

      // 4. Non-Windows routes to native Dart HTTP fetcher, not curl.exe.
      var httpCalled = false;
      final nonWin = await fetchUpdateFeedPlatform(
        Uri.parse(kGitHubLatestReleaseFeedUrl),
        headers: const {HttpHeaders.userAgentHeader: kUpdateUserAgent},
        timeout: kUpdateRequestTimeout,
        isWindows: false,
        processRunner: (_, _, {required timeout}) =>
            throw StateError('curl.exe must not run off Windows'),
        httpFetcher: (_, {required headers, required timeout}) async {
          httpCalled = true;
          return const UpdateFeedResponse(statusCode: 200, body: '{}');
        },
      );
      expect(httpCalled, isTrue);
      expect(nonWin.statusCode, 200);
    });
  });

  group('UpdateController logic', () {
    test('ignores drafts and prereleases', () async {
      var payload = _releaseJson(tagName: 'v0.2.9', draft: true);
      final controller = UpdateController(
        loadAppVersion: () async => '0.2.4',
        schedulePeriodicChecks: false,
        fetch: (_, {required headers, required timeout}) async =>
            UpdateFeedResponse(statusCode: 200, body: payload),
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await controller.checkNow();
      expect(controller.availableRelease, isNull);
      expect(controller.showLibraryBanner, isFalse);
      expect(controller.state, UpdateCheckState.upToDate);

      payload = _releaseJson(tagName: 'v0.2.9', prerelease: true);
      await controller.checkNow();
      expect(controller.availableRelease, isNull);
      expect(controller.showLibraryBanner, isFalse);
      expect(controller.state, UpdateCheckState.upToDate);
    });

    test('enforces 24-hour throttle across calls and restarts', () async {
      var clock = DateTime.utc(2026, 12, 7, 12, 0);
      var calls = 0;

      UpdateController makeController() => UpdateController(
        now: () => clock,
        loadAppVersion: () async => '0.2.4',
        schedulePeriodicChecks: false,
        fetch: (_, {required headers, required timeout}) async {
          calls++;
          return UpdateFeedResponse(
            statusCode: 200,
            body: _releaseJson(tagName: 'v0.2.5'),
          );
        },
      );

      final first = makeController();
      addTearDown(first.dispose);
      await first.initialize();
      await first.checkIfDue();
      expect(calls, 1);
      expect(first.availableRelease?.version.canonical, '0.2.5');

      // 23h59m later: still throttled.
      clock = clock.add(const Duration(hours: 23, minutes: 59));
      await first.checkIfDue();
      expect(calls, 1);

      // Fresh controller (simulated restart) within 24h: no network call, but
      // remembers last seen version and last check time.
      final relaunched = makeController();
      addTearDown(relaunched.dispose);
      await relaunched.initialize();
      await relaunched.checkIfDue();
      expect(calls, 1);
      expect(relaunched.availableRelease?.version.canonical, '0.2.5');
      expect(relaunched.showLibraryBanner, isTrue);

      // 1 minute later (24h elapsed): next automatic check runs.
      clock = clock.add(const Duration(minutes: 1));
      await relaunched.checkIfDue();
      expect(calls, 2);
    });

    test('Later hides notice per version across restarts and shows again for a newer version', () async {
      var latestTag = 'v0.2.5';
      UpdateController makeController() => UpdateController(
        loadAppVersion: () async => '0.2.4',
        schedulePeriodicChecks: false,
        fetch: (_, {required headers, required timeout}) async =>
            UpdateFeedResponse(
              statusCode: 200,
              body: _releaseJson(tagName: latestTag),
            ),
      );

      final first = makeController();
      addTearDown(first.dispose);
      await first.initialize();
      await first.checkNow();
      expect(first.showLibraryBanner, isTrue);

      await first.dismissForVersion();
      expect(first.showLibraryBanner, isFalse);

      // Simulated restart: dismissal persists for 0.2.5 before and after check.
      final restarted = makeController();
      addTearDown(restarted.dispose);
      await restarted.initialize();
      expect(restarted.availableRelease?.version.canonical, '0.2.5');
      expect(restarted.showLibraryBanner, isFalse);
      await restarted.checkNow();
      expect(restarted.showLibraryBanner, isFalse);

      // Newer version shows again.
      latestTag = 'v0.2.6';
      await restarted.checkNow();
      expect(restarted.availableRelease?.version.canonical, '0.2.6');
      expect(restarted.showLibraryBanner, isTrue);
    });

    test('opting back in triggers checkIfDue when overdue and throttles within 24 hours', () async {
      var clock = DateTime.utc(2026, 12, 7, 12, 0);
      var calls = 0;
      SharedPreferences.setMockInitialValues({kUpdateCheckEnabledPref: false});

      final controller = UpdateController(
        now: () => clock,
        loadAppVersion: () async => '0.2.4',
        schedulePeriodicChecks: false,
        fetch: (_, {required headers, required timeout}) async {
          calls++;
          return UpdateFeedResponse(
            statusCode: 200,
            body: _releaseJson(tagName: 'v0.2.5'),
          );
        },
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      expect(calls, 0);

      // Opting back in while overdue persists the setting and checks immediately.
      await controller.setEnabled(true);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kUpdateCheckEnabledPref), isTrue);
      expect(calls, 1);
      expect(controller.availableRelease?.version.canonical, '0.2.5');

      // Toggling off and back on within 24 hours stays throttled.
      clock = clock.add(const Duration(hours: 2));
      await controller.setEnabled(false);
      await controller.setEnabled(true);
      expect(calls, 1);

      // Toggling off and back on after 24 hours runs the overdue check.
      clock = clock.add(const Duration(hours: 22));
      await controller.setEnabled(false);
      await controller.setEnabled(true);
      expect(calls, 2);
    });

    test('switch off makes zero requests for both automatic and manual checks', () async {
      var calls = 0;
      final controller = UpdateController(
        loadAppVersion: () async => '0.2.4',
        schedulePeriodicChecks: false,
        fetch: (_, {required headers, required timeout}) async {
          calls++;
          return UpdateFeedResponse(
            statusCode: 200,
            body: _releaseJson(tagName: 'v0.2.9'),
          );
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await controller.setEnabled(false);

      await controller.checkIfDue();
      await controller.checkNow();
      expect(calls, 0);
      expect(controller.showLibraryBanner, isFalse);

      // Persists across restart with zero calls.
      final second = UpdateController(
        loadAppVersion: () async => '0.2.4',
        schedulePeriodicChecks: false,
        fetch: (_, {required headers, required timeout}) async {
          calls++;
          return UpdateFeedResponse(
            statusCode: 200,
            body: _releaseJson(tagName: 'v0.2.9'),
          );
        },
      );
      addTearDown(second.dispose);
      await second.initialize();
      await second.checkIfDue();
      await second.checkNow();
      expect(second.enabled, isFalse);
      expect(calls, 0);
    });

    test('offline, 403, and 429 stay silent on automatic checks and do not retry in a loop', () async {
      final scenarios = <Future<UpdateFeedResponse> Function()>[
        () async => throw const SocketException('offline'),
        () async => const UpdateFeedResponse(statusCode: 403, body: '{}'),
        () async => const UpdateFeedResponse(statusCode: 429, body: '{}'),
      ];

      for (final scenario in scenarios) {
        SharedPreferences.setMockInitialValues({});
        var clock = DateTime.utc(2026, 12, 7, 10, 0);
        var calls = 0;
        final controller = UpdateController(
          now: () => clock,
          loadAppVersion: () async => '0.2.4',
          schedulePeriodicChecks: false,
          fetch: (_, {required headers, required timeout}) {
            calls++;
            return scenario();
          },
        );
        await controller.initialize();
        await controller.checkIfDue();

        expect(calls, 1);
        expect(controller.state, UpdateCheckState.idle);
        expect(controller.showLibraryBanner, isFalse);

        // Retrying immediately within 24h makes no loop requests.
        clock = clock.add(const Duration(minutes: 10));
        await controller.checkIfDue();
        expect(calls, 1);

        // Next day retries once.
        clock = clock.add(const Duration(hours: 24));
        await controller.checkIfDue();
        expect(calls, 2);
        controller.dispose();
      }
    });

    test('Check now produces up to date, update available, and failure outcomes', () async {
      late Future<UpdateFeedResponse> Function() handler;
      final controller = UpdateController(
        loadAppVersion: () async => '0.2.4',
        schedulePeriodicChecks: false,
        fetch: (_, {required headers, required timeout}) => handler(),
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      // 1. Up to date.
      handler = () async => UpdateFeedResponse(
        statusCode: 200,
        body: _releaseJson(tagName: 'v0.2.4'),
      );
      await controller.checkNow();
      expect(controller.state, UpdateCheckState.upToDate);
      expect(controller.statusMessage, "You're up to date (0.2.4)");

      // 2. Update available (also checks semantic 0.2.10 > 0.2.4).
      handler = () async => UpdateFeedResponse(
        statusCode: 200,
        body: _releaseJson(tagName: 'v0.2.10'),
      );
      await controller.checkNow();
      expect(controller.state, UpdateCheckState.updateAvailable);
      expect(controller.statusMessage, 'Update available (0.2.10)');
      expect(controller.availableRelease?.version.canonical, '0.2.10');

      // 3. Failure (rate limit / malformed tag / offline).
      handler = () async => const UpdateFeedResponse(statusCode: 429, body: '');
      await controller.checkNow();
      expect(controller.state, UpdateCheckState.failed);
      expect(controller.statusMessage, "Couldn't check right now");

      // Malformed tag also fails cleanly.
      handler = () async => UpdateFeedResponse(
        statusCode: 200,
        body: _releaseJson(tagName: 'not-a-tag'),
      );
      await controller.checkNow();
      expect(controller.state, UpdateCheckState.failed);
      expect(controller.statusMessage, "Couldn't check right now");
    });

    test('manual check overlaps an in-flight automatic check without duplicate fetches', () async {
      final completer = Completer<UpdateFeedResponse>();
      var calls = 0;
      final controller = UpdateController(
        loadAppVersion: () async => '0.2.4',
        schedulePeriodicChecks: false,
        fetch: (_, {required headers, required timeout}) {
          calls++;
          return completer.future;
        },
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      final autoFuture = controller.checkIfDue();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);

      final manualFuture = controller.checkNow();
      expect(controller.isChecking, isTrue);
      expect(calls, 1);

      completer.complete(const UpdateFeedResponse(statusCode: 429, body: ''));
      await Future.wait([autoFuture, manualFuture]);

      // Because a manual caller joined the in-flight request, the failure is
      // surfaced to Settings > About without sending a second HTTP call.
      expect(calls, 1);
      expect(controller.state, UpdateCheckState.failed);
      expect(controller.statusMessage, "Couldn't check right now");
    });

    test('opting out while a check is in flight still reserves the 24-hour timestamp', () async {
      var clock = DateTime.utc(2026, 12, 7, 12, 0);
      final completer = Completer<UpdateFeedResponse>();
      var calls = 0;
      final controller = UpdateController(
        now: () => clock,
        loadAppVersion: () async => '0.2.4',
        schedulePeriodicChecks: false,
        fetch: (_, {required headers, required timeout}) {
          calls++;
          return completer.future;
        },
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      final inFlight = controller.checkIfDue();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);

      // User turns checking off while the request is in flight, then back on.
      await controller.setEnabled(false);
      expect(controller.lastCheckedAt, clock);

      await controller.setEnabled(true);
      // Completing the stale in-flight fetch must not resurrect its result.
      completer.complete(
        UpdateFeedResponse(
          statusCode: 200,
          body: _releaseJson(tagName: 'v0.2.9'),
        ),
      );
      await inFlight;
      expect(controller.availableRelease, isNull);

      // Automatic check within 24 hours must not make an extra fetch.
      clock = clock.add(const Duration(hours: 1));
      await controller.checkIfDue();
      expect(calls, 1);
    });
  });

  group('Library banner and Settings > About widgets', () {
    testWidgets(
      'Library banner uses reading theme (Parchment & Midnight Blue), launches links, hides on Later, and announces once',
      (tester) async {
        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);
        await store.ensureLoaded();

        final controller = UpdateController(
          loadAppVersion: () async => '0.2.4',
          platform: UpdatePlatform.linux,
          schedulePeriodicChecks: false,
          fetch: (_, {required headers, required timeout}) async =>
              UpdateFeedResponse(
                statusCode: 200,
                body: _releaseJson(
                  tagName: 'v0.2.9',
                  htmlUrl:
                      'https://github.com/rRexhepi/echoleaf-app/releases/tag/v0.2.9',
                ),
              ),
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        await controller.checkNow();

        final announcements = <String>[];
        tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<
          dynamic
        >(SystemChannels.accessibility, (message) async {
          if (message is Map && message['type'] == 'announce') {
            final data = message['data'] as Map?;
            final text = data?['message'] as String?;
            if (text != null) announcements.add(text);
          }
          return null;
        });
        addTearDown(
          () => tester.binding.defaultBinaryMessenger
              .setMockDecodedMessageHandler<dynamic>(
                SystemChannels.accessibility,
                null,
              ),
        );

        final launched = <(Uri, LaunchMode)>[];
        Widget buildHarness(ReaderTheme readerTheme) {
          final palette = resolveReaderPalette(readerTheme, Brightness.light);
          return MaterialApp(
            theme: buildReaderThemeData(palette),
            home: LibraryScreen(
              store: store,
              updateController: controller,
              updateUrlLauncher: (uri, {mode = LaunchMode.platformDefault}) async {
                launched.add((uri, mode));
                return true;
              },
              currentTheme: AppThemeChoice.reading,
              onThemeChanged: (_) {},
              pageTurnMode: PageTurnMode.curl,
              onPageTurnModeChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.sentence,
              onReadAlongModeChanged: (_) {},
              onOpenBook: (_) {},
            ),
          );
        }

        // 1. Parchment theme
        await tester.pumpWidget(buildHarness(ReaderTheme.paper));
        await tester.pumpAndSettle();

        expect(find.text('Echoleaf 0.2.9 is available'), findsOneWidget);
        expect(find.text('Download'), findsOneWidget);
        expect(find.text("What's new"), findsOneWidget);
        expect(find.text('Later'), findsOneWidget);
        expect(announcements, ['Echoleaf 0.2.9 is available']);

        final parchmentSurface = tester
            .widget<Material>(
              find.byKey(const ValueKey<String>('update_notice_banner')),
            )
            .color;
        expect(
          parchmentSurface,
          readerSurfaceChrome(
            resolveReaderPalette(ReaderTheme.paper, Brightness.light),
          ),
        );

        // 2. Switching to Midnight Blue updates banner surface and does NOT
        // re-announce the same version.
        await tester.pumpWidget(buildHarness(ReaderTheme.midnight));
        await tester.pumpAndSettle();

        final midnightSurface = tester
            .widget<Material>(
              find.byKey(const ValueKey<String>('update_notice_banner')),
            )
            .color;
        expect(
          midnightSurface,
          readerSurfaceChrome(
            resolveReaderPalette(ReaderTheme.midnight, Brightness.light),
          ),
        );
        expect(midnightSurface, isNot(parchmentSurface));
        expect(announcements, ['Echoleaf 0.2.9 is available']);

        // 3. Download and What's new launch the exact URLs.
        await tester.tap(find.text('Download'));
        await tester.pump();
        await tester.tap(find.text("What's new"));
        await tester.pump();

        expect(launched, [
          (
            Uri.parse('https://rrexhepi.github.io/echoleaf-app/#linux'),
            LaunchMode.externalApplication,
          ),
          (
            Uri.parse(
              'https://github.com/rRexhepi/echoleaf-app/releases/tag/v0.2.9',
            ),
            LaunchMode.externalApplication,
          ),
        ]);

        // 4. Later hides the banner.
        await tester.tap(find.text('Later'));
        await tester.pumpAndSettle();
        expect(find.text('Echoleaf 0.2.9 is available'), findsNothing);
      },
    );

    testWidgets(
      'showing and dismissing the library banner preserves scroll position',
      (tester) async {
        tester.view.physicalSize = const Size(390, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final books = List<StoredBook>.generate(
          16,
          (i) => StoredBook(
            id: 'book-$i',
            title: 'Book $i',
            author: 'Author $i',
            segments: const [],
            addedAt: DateTime.utc(2026, 12, 1),
          ),
        );
        final store = LibraryStore(storage: _FixedLibraryStorage(books));
        addTearDown(store.dispose);
        await store.ensureLoaded();

        final controller = UpdateController(
          loadAppVersion: () async => '0.2.4',
          platform: UpdatePlatform.android,
          schedulePeriodicChecks: false,
          fetch: (_, {required headers, required timeout}) async =>
              UpdateFeedResponse(
                statusCode: 200,
                body: _releaseJson(tagName: 'v0.2.9'),
              ),
        );
        addTearDown(controller.dispose);
        await controller.initialize();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: LibraryScreen(
              store: store,
              updateController: controller,
              currentTheme: AppThemeChoice.reading,
              onThemeChanged: (_) {},
              pageTurnMode: PageTurnMode.slide,
              onPageTurnModeChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.sentence,
              onReadAlongModeChanged: (_) {},
              onOpenBook: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final gridScroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        gridScroll.position.jumpTo(320);
        await tester.pump();
        expect(gridScroll.position.pixels, 320);

        // Banner arrives: grid must not remount or reset scroll offset.
        await controller.checkNow();
        await tester.pumpAndSettle();
        expect(find.text('Echoleaf 0.2.9 is available'), findsOneWidget);
        expect(
          tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels,
          320,
        );

        // Dismiss via Later: grid must keep scroll offset.
        await tester.tap(find.text('Later'));
        await tester.pumpAndSettle();
        expect(find.text('Echoleaf 0.2.9 is available'), findsNothing);
        expect(
          tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels,
          320,
        );
      },
    );

    testWidgets('Library banner buttons are keyboard-reachable on desktop', (
      tester,
    ) async {
      final launched = <Uri>[];
      var dismissed = false;
      final release = AppUpdateRelease(
        version: const AppSemanticVersion(0, 2, 9),
        releaseUrl: Uri.parse(
          'https://github.com/rRexhepi/echoleaf-app/releases/tag/v0.2.9',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: UpdateNoticeBanner(
              release: release,
              downloadUri: downloadUriForPlatform(UpdatePlatform.windows),
              urlLauncher: (uri, {mode = LaunchMode.platformDefault}) async {
                launched.add(uri);
                return true;
              },
              announceOnce: false,
              onLater: () => dismissed = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tab to Download -> activate with Enter.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(launched.single.toString(), 'https://rrexhepi.github.io/echoleaf-app/#windows');

      // Tab to What's new -> activate with Space.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(
        launched.last.toString(),
        'https://github.com/rRexhepi/echoleaf-app/releases/tag/v0.2.9',
      );

      // Tab to Later -> activate with Enter.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(dismissed, isTrue);
    });

    testWidgets(
      'Settings > About shows Check for updates switch, Check now states, notice, and About summary',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        var calls = 0;
        late Future<UpdateFeedResponse> Function() handler;
        final controller = UpdateController(
          loadAppVersion: () async => '0.2.4',
          platform: UpdatePlatform.android,
          schedulePeriodicChecks: false,
          fetch: (_, {required headers, required timeout}) {
            calls++;
            return handler();
          },
        );
        addTearDown(controller.dispose);
        await controller.initialize();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: SettingsScreen(
              currentTheme: AppThemeChoice.reading,
              onThemeChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.sentence,
              onReadAlongModeChanged: (_) {},
              appVersion: '0.2.4',
              updateController: controller,
              urlLauncher: (_, {mode = LaunchMode.platformDefault}) async =>
                  true,
              modelDownloadedChecker: (_) async => false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('About'));
        await tester.pumpAndSettle();

        expect(find.text('Check for updates'), findsOneWidget);
        expect(find.text('Check now'), findsOneWidget);
        expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

        // 1. Up to date
        handler = () async => UpdateFeedResponse(
          statusCode: 200,
          body: _releaseJson(tagName: 'v0.2.4'),
        );
        await tester.tap(find.text('Check now'));
        await tester.pumpAndSettle();
        expect(find.text("You're up to date (0.2.4)"), findsOneWidget);
        expect(
          tester.widget<AppFolderTile>(find.byType(AppFolderTile).last).summary,
          'v0.2.4',
        );

        // 2. Update available -> shows notice without duplicating headline or Later
        handler = () async => UpdateFeedResponse(
          statusCode: 200,
          body: _releaseJson(tagName: 'v0.2.9'),
        );
        await tester.tap(find.text('Check now'));
        await tester.pumpAndSettle();
        expect(find.text('Update available (0.2.9)'), findsOneWidget);
        expect(find.text('Echoleaf 0.2.9 is available'), findsOneWidget);
        expect(find.text('Download'), findsOneWidget);
        expect(find.text("What's new"), findsOneWidget);
        expect(find.text('Later'), findsNothing);
        expect(
          tester.widget<AppFolderTile>(find.byType(AppFolderTile).last).summary,
          'v0.2.4 · Update available',
        );

        // Even after dismissing the library banner with Later, About still
        // shows Download and What's new for the available release.
        await controller.dismissForVersion();
        await tester.pumpAndSettle();
        expect(controller.showLibraryBanner, isFalse);
        expect(find.text('Echoleaf 0.2.9 is available'), findsOneWidget);
        expect(find.text('Download'), findsOneWidget);
        expect(find.text("What's new"), findsOneWidget);

        // 3. Failure -> shows Couldn't check right now
        handler = () async => const UpdateFeedResponse(statusCode: 429, body: '');
        await tester.tap(find.text('Check now'));
        await tester.pumpAndSettle();
        expect(find.text("Couldn't check right now"), findsOneWidget);

        // 4. Switch off -> zero calls even if tapping Check now
        final callsBeforeOff = calls;
        await tester.tap(find.byType(Switch));
        await tester.pumpAndSettle();
        expect(controller.enabled, isFalse);
        await tester.tap(find.text('Check now'));
        await tester.pumpAndSettle();
        expect(calls, callsBeforeOff);
      },
    );

    testWidgets(
      'Settings > About hides update controls when no UpdateController is supplied',
      (tester) async {
        tester.view.physicalSize = const Size(900, 700);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: SettingsScreen(
              currentTheme: AppThemeChoice.reading,
              onThemeChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.sentence,
              onReadAlongModeChanged: (_) {},
              appVersion: '0.2.4',
              modelDownloadedChecker: (_) async => false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('About'));
        await tester.pumpAndSettle();

        expect(find.text('Version'), findsOneWidget);
        expect(find.text('Licences'), findsOneWidget);
        expect(find.text('Check for updates'), findsNothing);
        expect(find.text('Check now'), findsNothing);
        expect(find.byType(Switch), findsNothing);
      },
    );

    testWidgets(
      'banner announces only once the library route becomes current (not under Reader or Settings)',
      (tester) async {
        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);
        await store.ensureLoaded();

        final completer = Completer<UpdateFeedResponse>();
        final controller = UpdateController(
          loadAppVersion: () async => '0.2.4',
          platform: UpdatePlatform.android,
          schedulePeriodicChecks: false,
          fetch: (_, {required headers, required timeout}) => completer.future,
        );
        addTearDown(controller.dispose);
        await controller.initialize();

        final announcements = <String>[];
        tester.binding.defaultBinaryMessenger.setMockDecodedMessageHandler<
          dynamic
        >(SystemChannels.accessibility, (message) async {
          if (message is Map && message['type'] == 'announce') {
            final data = message['data'] as Map?;
            final text = data?['message'] as String?;
            if (text != null) announcements.add(text);
          }
          return null;
        });
        addTearDown(
          () => tester.binding.defaultBinaryMessenger
              .setMockDecodedMessageHandler<dynamic>(
                SystemChannels.accessibility,
                null,
              ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: LibraryScreen(
              store: store,
              updateController: controller,
              currentTheme: AppThemeChoice.reading,
              onThemeChanged: (_) {},
              pageTurnMode: PageTurnMode.slide,
              onPageTurnModeChanged: (_) {},
              defaultHighlightColor: HighlightColor.amber,
              onDefaultHighlightColorChanged: (_) {},
              swipeToFlipEnabled: false,
              onSwipeToFlipChanged: (_) {},
              readAlongMode: ReadAlongMode.sentence,
              onReadAlongModeChanged: (_) {},
              onOpenBook: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Push Settings on top of Library before the check completes.
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();

        final checkFuture = controller.checkIfDue();
        completer.complete(
          UpdateFeedResponse(
            statusCode: 200,
            body: _releaseJson(tagName: 'v0.2.9'),
          ),
        );
        await checkFuture;
        await tester.pumpAndSettle();

        // Must not announce while Settings covers Library.
        expect(announcements, isEmpty);

        // Pop Settings back to Library -> announces once now that Library is current.
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(find.text('Echoleaf 0.2.9 is available'), findsOneWidget);
        expect(announcements, ['Echoleaf 0.2.9 is available']);

        // Re-opening and closing Settings must not announce the same version again.
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(announcements, ['Echoleaf 0.2.9 is available']);
      },
    );

    testWidgets(
      'InkAndEchoApp runs launch check, 24-hour running timer, and resume checks cleanly',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'inkandecho.hasCompletedOnboarding': true,
        });
        var clock = DateTime.utc(2026, 12, 7, 12, 0);
        var calls = 0;
        var latestTag = 'v0.2.4';

        final store = LibraryStore(storage: _EmptyLibraryStorage());
        addTearDown(store.dispose);
        final controller = UpdateController(
          now: () => clock,
          loadAppVersion: () async => '0.2.4',
          platform: UpdatePlatform.linux,
          schedulePeriodicChecks: true,
          fetch: (_, {required headers, required timeout}) async {
            calls++;
            return UpdateFeedResponse(
              statusCode: 200,
              body: _releaseJson(tagName: latestTag),
            );
          },
        );
        try {
          await tester.pumpWidget(
            InkAndEchoApp(store: store, updateController: controller),
          );
          await tester.pumpAndSettle();
          expect(calls, 1);

          void cycleBackgroundAndResume() {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.hidden,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.paused,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.hidden,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
          }

          // Resume within 24 hours does not trigger an extra fetch.
          clock = clock.add(const Duration(hours: 12));
          cycleBackgroundAndResume();
          await tester.pump(const Duration(hours: 12));
          expect(calls, 1);

          // Advancing the remaining 12 hours fires the running 24-hour timer.
          latestTag = 'v0.2.9';
          clock = clock.add(const Duration(hours: 12));
          await tester.pump(const Duration(hours: 12));
          await tester.pumpAndSettle();
          expect(calls, 2);
          expect(find.text('Echoleaf 0.2.9 is available'), findsOneWidget);

          // Resuming after another 24 hours checks via lifecycle listener.
          clock = clock.add(const Duration(hours: 24));
          cycleBackgroundAndResume();
          await tester.pumpAndSettle();
          expect(calls, 3);

          await tester.pumpWidget(const SizedBox.shrink());
        } finally {
          controller.dispose();
        }
      },
    );
  });
}
