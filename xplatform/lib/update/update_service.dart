import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Official GitHub latest-release endpoint used in production builds.
const String kGitHubLatestReleaseFeedUrl =
    'https://api.github.com/repos/rRexhepi/echoleaf-app/releases/latest';

/// Generic User-Agent sent with update checks (no device or user data).
const String kUpdateUserAgent = 'Echoleaf';

/// Timeout applied to connection and full response read.
const Duration kUpdateRequestTimeout = Duration(seconds: 10);

/// Minimum interval between automatic update checks.
const Duration kUpdateCheckInterval = Duration(hours: 24);

/// Upper bound on release feed response size (512 KiB).
const int kMaxUpdateFeedBytes = 512 * 1024;

/// Compile-time QA feed override (`--dart-define=ECHOLEAF_UPDATE_FEED=<url>`).
/// Ignored unconditionally in release builds (`kReleaseMode == true`).
const String _kCompiledUpdateFeedOverride = String.fromEnvironment(
  'ECHOLEAF_UPDATE_FEED',
);

const String kUpdateCheckEnabledPref = 'inkandecho.updateCheckEnabled';
const String kUpdateLastCheckedAtPref = 'inkandecho.updateLastCheckedAtMs';
const String kUpdateLastSeenReleasePref = 'inkandecho.updateLastSeenRelease';
const String kUpdateDismissedVersionPref = 'inkandecho.updateDismissedVersion';

final Uri kDefaultReleasesPageUri = Uri.parse(
  'https://github.com/rRexhepi/echoleaf-app/releases',
);

/// Resolves the update feed URL. Release builds always use GitHub.
Uri resolveUpdateFeedUri({
  String? feedOverride,
  bool isReleaseMode = kReleaseMode,
}) {
  final defaultUri = Uri.parse(kGitHubLatestReleaseFeedUrl);
  if (isReleaseMode) return defaultUri;
  final raw = (feedOverride ?? _kCompiledUpdateFeedOverride).trim();
  if (raw.isEmpty) return defaultUri;
  final parsed = Uri.tryParse(raw);
  if (parsed == null ||
      (parsed.scheme != 'http' && parsed.scheme != 'https') ||
      parsed.host.isEmpty) {
    return defaultUri;
  }
  return parsed;
}

enum UpdatePlatform { android, windows, linux, other }

UpdatePlatform currentUpdatePlatform() {
  if (Platform.isAndroid) return UpdatePlatform.android;
  if (Platform.isWindows) return UpdatePlatform.windows;
  if (Platform.isLinux) return UpdatePlatform.linux;
  return UpdatePlatform.other;
}

/// Returns the install page URL anchored to [platform]'s tab.
Uri downloadUriForPlatform([UpdatePlatform? platform]) {
  final fragment = switch (platform ?? currentUpdatePlatform()) {
    UpdatePlatform.android => 'android',
    UpdatePlatform.windows => 'windows',
    UpdatePlatform.linux => 'linux',
    UpdatePlatform.other => '',
  };
  return Uri(
    scheme: 'https',
    host: 'rrexhepi.github.io',
    path: '/echoleaf-app/',
    fragment: fragment.isEmpty ? null : fragment,
  );
}

/// Strict three-part numeric semantic version (`major.minor.patch`).
/// Accepts optional leading `v`/`V` and optional `+build` metadata.
@immutable
class AppSemanticVersion implements Comparable<AppSemanticVersion> {
  final int major;
  final int minor;
  final int patch;

  const AppSemanticVersion(this.major, this.minor, this.patch);

  static final RegExp _pattern = RegExp(
    r'^[vV]?(\d+)\.(\d+)\.(\d+)(?:\+[0-9A-Za-z.-]+)?$',
  );

  static AppSemanticVersion? tryParse(String? raw) {
    if (raw == null) return null;
    final match = _pattern.firstMatch(raw.trim());
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) return null;
    return AppSemanticVersion(major, minor, patch);
  }

  String get canonical => '$major.$minor.$patch';

  @override
  int compareTo(AppSemanticVersion other) {
    final byMajor = major.compareTo(other.major);
    if (byMajor != 0) return byMajor;
    final byMinor = minor.compareTo(other.minor);
    if (byMinor != 0) return byMinor;
    return patch.compareTo(other.patch);
  }

  bool operator >(AppSemanticVersion other) => compareTo(other) > 0;
  bool operator >=(AppSemanticVersion other) => compareTo(other) >= 0;
  bool operator <(AppSemanticVersion other) => compareTo(other) < 0;
  bool operator <=(AppSemanticVersion other) => compareTo(other) <= 0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppSemanticVersion &&
          major == other.major &&
          minor == other.minor &&
          patch == other.patch;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => canonical;
}

/// Metadata parsed from a published GitHub release.
@immutable
class AppUpdateRelease {
  final AppSemanticVersion version;
  final Uri releaseUrl;
  final String body;

  const AppUpdateRelease({
    required this.version,
    required this.releaseUrl,
    this.body = '',
  });

  String toPrefJson() => jsonEncode(<String, String>{
    'version': version.canonical,
    'url': releaseUrl.toString(),
  });

  static AppUpdateRelease? fromPrefJson(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final version = AppSemanticVersion.tryParse(decoded['version'] as String?);
      if (version == null) return null;
      return AppUpdateRelease(
        version: version,
        releaseUrl: _sanitizeReleaseUrl(decoded['url']),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppUpdateRelease &&
          version == other.version &&
          releaseUrl == other.releaseUrl &&
          body == other.body;

  @override
  int get hashCode => Object.hash(version, releaseUrl, body);
}

@immutable
class UpdateFeedResponse {
  final int statusCode;
  final String body;

  const UpdateFeedResponse({required this.statusCode, required this.body});
}

typedef UpdateFeedFetcher = Future<UpdateFeedResponse> Function(
  Uri uri, {
  required Map<String, String> headers,
  required Duration timeout,
});

typedef UpdateProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  required Duration timeout,
});

typedef UpdateClock = DateTime Function();
typedef UpdateAppVersionLoader = Future<String?> Function();

/// Resolves the Windows built-in Schannel `curl.exe` under `SystemRoot\System32`
/// so another `curl` binary on `PATH` is not accidentally used.
String resolveWindowsCurlExecutable({Map<String, String>? environment}) {
  final env = environment ?? Platform.environment;
  final rawRoot = env['SystemRoot'] ?? env['SYSTEMROOT'] ?? env['WINDIR'] ?? '';
  final systemRoot = rawRoot.trim();
  if (systemRoot.isEmpty) {
    return r'C:\Windows\System32\curl.exe';
  }
  final needsSep = !systemRoot.endsWith(r'\') && !systemRoot.endsWith('/');
  return '$systemRoot${needsSep ? r'\' : ''}System32\\curl.exe';
}

/// Builds the argument array for Windows `curl.exe` without a shell.
///
/// Places `-q` first to disable user `.curlrc`/`_curlrc` configuration, sends
/// a single request without following redirects, caps total/connect time and
/// response size, sets the generic User-Agent, and appends `\n%{http_code}` so
/// rate-limit statuses (403/429) are preserved.
List<String> buildWindowsCurlUpdateArguments(
  Uri uri, {
  required Map<String, String> headers,
  required Duration timeout,
}) {
  final maxSeconds = timeout.inSeconds < 1 ? 1 : timeout.inSeconds;
  final userAgent = headers[HttpHeaders.userAgentHeader] ?? kUpdateUserAgent;
  final accept = headers[HttpHeaders.acceptHeader];
  return <String>[
    '-q',
    '-sS',
    '--max-time',
    '$maxSeconds',
    '--connect-timeout',
    '$maxSeconds',
    '--max-filesize',
    '$kMaxUpdateFeedBytes',
    '-A',
    userAgent,
    if (accept != null && accept.isNotEmpty) ...['-H', 'Accept: $accept'],
    '-w',
    '\n%{http_code}',
    '--',
    uri.toString(),
  ];
}

Future<ProcessResult> _runProcessWithTimeout(
  String executable,
  List<String> arguments, {
  required Duration timeout,
}) async {
  final process = await Process.start(executable, arguments, runInShell: false);
  final stdoutBytes = <int>[];
  final stderrBytes = <int>[];
  var oversized = false;

  final stdoutSub = process.stdout.listen((chunk) {
    if (stdoutBytes.length + chunk.length > kMaxUpdateFeedBytes + 64) {
      oversized = true;
      process.kill();
      return;
    }
    stdoutBytes.addAll(chunk);
  });
  final stderrSub = process.stderr.listen((chunk) {
    if (stderrBytes.length < 4096) {
      stderrBytes.addAll(chunk);
    }
  });
  final stdoutDone = stdoutSub.asFuture<void>();
  final stderrDone = stderrSub.asFuture<void>();

  try {
    final exitCode = await process.exitCode.timeout(timeout);
    await Future.wait([stdoutDone, stderrDone]).timeout(
      const Duration(seconds: 1),
    );
    if (oversized) {
      throw const FormatException('Update feed response too large');
    }
    return ProcessResult(
      process.pid,
      exitCode,
      utf8.decode(stdoutBytes, allowMalformed: true),
      utf8.decode(stderrBytes, allowMalformed: true),
    );
  } on TimeoutException {
    process.kill();
    unawaited(stdoutSub.cancel());
    unawaited(stderrSub.cancel());
    rethrow;
  }
}

/// Windows update fetcher using the system `curl.exe` (Schannel TLS store).
Future<UpdateFeedResponse> fetchUpdateFeedWindowsCurl(
  Uri uri, {
  required Map<String, String> headers,
  required Duration timeout,
  UpdateProcessRunner? processRunner,
  Map<String, String>? environment,
}) async {
  final executable = resolveWindowsCurlExecutable(environment: environment);
  final args = buildWindowsCurlUpdateArguments(
    uri,
    headers: headers,
    timeout: timeout,
  );
  final result = await (processRunner ?? _runProcessWithTimeout)(
    executable,
    args,
    timeout: timeout,
  );
  if (result.exitCode != 0) {
    throw ProcessException(
      executable,
      args,
      '${result.stderr}'.trim(),
      result.exitCode,
    );
  }
  final raw = '${result.stdout}';
  final splitAt = raw.lastIndexOf('\n');
  if (splitAt < 0) {
    throw const FormatException('Missing HTTP status code from curl.exe');
  }
  final body = raw.substring(0, splitAt);
  if (utf8.encode(body).length > kMaxUpdateFeedBytes) {
    throw const FormatException('Update feed response too large');
  }
  final statusCode = int.tryParse(raw.substring(splitAt + 1).trim());
  if (statusCode == null || statusCode < 100 || statusCode > 599) {
    throw const FormatException('Invalid HTTP status code from curl.exe');
  }
  return UpdateFeedResponse(statusCode: statusCode, body: body);
}

/// Platform-aware default fetcher: uses Windows `curl.exe` (Schannel TLS) on
/// Windows and native `dart:io` [HttpClient] on Android and Linux.
Future<UpdateFeedResponse> fetchUpdateFeedPlatform(
  Uri uri, {
  required Map<String, String> headers,
  required Duration timeout,
  bool? isWindows,
  UpdateProcessRunner? processRunner,
  Map<String, String>? environment,
  UpdateFeedFetcher? httpFetcher,
}) {
  if (isWindows ?? Platform.isWindows) {
    return fetchUpdateFeedWindowsCurl(
      uri,
      headers: headers,
      timeout: timeout,
      processRunner: processRunner,
      environment: environment,
    );
  }
  return (httpFetcher ?? fetchUpdateFeedHttp)(
    uri,
    headers: headers,
    timeout: timeout,
  );
}

/// Default `dart:io` fetcher: single unauthenticated request with redirects
/// disabled, no query parameters added, generic `User-Agent: Echoleaf`, and a
/// strict 10-second timeout.
Future<UpdateFeedResponse> fetchUpdateFeedHttp(
  Uri uri, {
  required Map<String, String> headers,
  required Duration timeout,
}) async {
  final client = HttpClient()
    ..connectionTimeout = timeout
    ..userAgent = headers[HttpHeaders.userAgentHeader] ?? kUpdateUserAgent;
  try {
    return await () async {
      final request = await client.getUrl(uri);
      request.followRedirects = false;
      headers.forEach(request.headers.set);
      final response = await request.close();
      final bytes = <int>[];
      await for (final chunk in response) {
        if (bytes.length + chunk.length > kMaxUpdateFeedBytes) {
          throw const FormatException('Update feed response too large');
        }
        bytes.addAll(chunk);
      }
      return UpdateFeedResponse(
        statusCode: response.statusCode,
        body: utf8.decode(bytes, allowMalformed: true),
      );
    }().timeout(timeout);
  } finally {
    client.close(force: true);
  }
}

Uri _sanitizeReleaseUrl(Object? raw) {
  if (raw is String) {
    final parsed = Uri.tryParse(raw.trim());
    if (parsed != null &&
        (parsed.scheme == 'https' || parsed.scheme == 'http') &&
        parsed.host.isNotEmpty) {
      return parsed;
    }
  }
  return kDefaultReleasesPageUri;
}

({bool valid, bool ignored, AppUpdateRelease? release}) _parseReleasePayload(
  String responseBody,
) {
  final Object? decoded;
  try {
    decoded = jsonDecode(responseBody);
  } catch (_) {
    return (valid: false, ignored: false, release: null);
  }
  if (decoded is! Map<String, dynamic>) {
    return (valid: false, ignored: false, release: null);
  }
  if (decoded['draft'] == true || decoded['prerelease'] == true) {
    return (valid: true, ignored: true, release: null);
  }
  final tagRaw = decoded['tag_name'];
  final version = tagRaw is String ? AppSemanticVersion.tryParse(tagRaw) : null;
  if (version == null) {
    return (valid: false, ignored: false, release: null);
  }
  final bodyRaw = decoded['body'];
  return (
    valid: true,
    ignored: false,
    release: AppUpdateRelease(
      version: version,
      releaseUrl: _sanitizeReleaseUrl(decoded['html_url']),
      body: bodyRaw is String ? bodyRaw : '',
    ),
  );
}

/// Single state representation for update checking and Settings > About UI.
enum UpdateCheckState { idle, checking, upToDate, updateAvailable, failed }

/// Manages daily GitHub release checks, persistence, "Later" dismissal per
/// version, and Settings > About manual checks.
class UpdateController extends ChangeNotifier {
  final UpdateFeedFetcher _fetch;
  final UpdateClock _now;
  final UpdateAppVersionLoader _loadAppVersion;
  final Uri _feedUri;
  final UpdatePlatform _platform;
  final bool _schedulePeriodicChecks;

  SharedPreferences? _prefs;
  bool _initialized = false;
  bool _disposed = false;

  bool _enabled = true;
  DateTime? _lastCheckedAt;
  AppSemanticVersion? _currentVersion;
  AppUpdateRelease? _lastSeenRelease;
  String? _dismissedVersion;
  String? _announcedVersion;

  UpdateCheckState _state = UpdateCheckState.idle;
  Future<UpdateCheckState>? _inFlightCheck;
  bool _inFlightHasManualCaller = false;
  int _checkEpoch = 0;
  Timer? _scheduledTimer;

  UpdateController({
    UpdateFeedFetcher? fetch,
    UpdateClock? now,
    UpdateAppVersionLoader? loadAppVersion,
    Uri? feedUri,
    String? feedOverride,
    bool isReleaseMode = kReleaseMode,
    UpdatePlatform? platform,
    bool schedulePeriodicChecks = true,
  }) : _fetch = fetch ?? fetchUpdateFeedPlatform,
       _now = now ?? (() => DateTime.now().toUtc()),
       _loadAppVersion = loadAppVersion ?? _defaultLoadAppVersion,
       _feedUri =
           feedUri ??
           resolveUpdateFeedUri(
             feedOverride: feedOverride,
             isReleaseMode: isReleaseMode,
           ),
       _platform = platform ?? currentUpdatePlatform(),
       _schedulePeriodicChecks = schedulePeriodicChecks;

  static Future<String?> _defaultLoadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final version = info.version.trim();
      return version.isEmpty ? null : version;
    } catch (_) {
      return null;
    }
  }

  Uri get feedUri => _feedUri;
  Uri get downloadUri => downloadUriForPlatform(_platform);
  bool get isInitialized => _initialized;
  bool get enabled => _enabled;
  bool get isChecking => _state == UpdateCheckState.checking;
  UpdateCheckState get state => _state;
  DateTime? get lastCheckedAt => _lastCheckedAt;
  AppSemanticVersion? get currentVersion => _currentVersion;
  AppUpdateRelease? get lastSeenRelease => _lastSeenRelease;
  String? get dismissedVersion => _dismissedVersion;

  /// The newer stable release available for this installation, or `null`.
  AppUpdateRelease? get availableRelease {
    if (!_enabled) return null;
    final current = _currentVersion;
    final latest = _lastSeenRelease;
    if (current == null || latest == null) return null;
    return latest.version > current ? latest : null;
  }

  /// Whether the library banner should currently be shown.
  bool get showLibraryBanner {
    final available = availableRelease;
    if (available == null) return false;
    final dismissed = AppSemanticVersion.tryParse(_dismissedVersion);
    return dismissed == null || available.version > dismissed;
  }

  /// Whether an automatic check is due under the 24-hour throttle.
  bool get isCheckDue {
    if (!_enabled) return false;
    final last = _lastCheckedAt;
    if (last == null) return true;
    final currentNow = _now().toUtc();
    final elapsed = currentNow.difference(last);
    return elapsed >= kUpdateCheckInterval ||
        last.isAfter(currentNow.add(const Duration(minutes: 5)));
  }

  /// Subtitle text for the "Check now" row in Settings > About.
  String get statusMessage {
    if (!_enabled) return 'Turn on Check for updates to check.';
    return switch (_state) {
      UpdateCheckState.checking => 'Checking for updates…',
      UpdateCheckState.failed => "Couldn't check right now",
      UpdateCheckState.updateAvailable =>
        availableRelease != null
            ? 'Update available (${availableRelease!.version.canonical})'
            : _upToDateLabel,
      UpdateCheckState.upToDate => _upToDateLabel,
      UpdateCheckState.idle =>
        availableRelease != null
            ? 'Update available (${availableRelease!.version.canonical})'
            : 'Not checked yet',
    };
  }

  String get _upToDateLabel {
    final current = _currentVersion;
    return current == null
        ? "You're up to date"
        : "You're up to date (${current.canonical})";
  }

  Future<void> initialize([SharedPreferences? prefs]) async {
    if (_disposed) return;
    _prefs = prefs ?? _prefs ?? await _safeGetPrefs();
    final p = _prefs;
    if (p != null) {
      _enabled = p.getBool(kUpdateCheckEnabledPref) ?? true;
      final checkedMs = p.getInt(kUpdateLastCheckedAtPref);
      _lastCheckedAt = checkedMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(checkedMs, isUtc: true);
      _dismissedVersion = p.getString(kUpdateDismissedVersionPref);
      _lastSeenRelease = AppUpdateRelease.fromPrefJson(
        p.getString(kUpdateLastSeenReleasePref),
      );
    }

    await _ensureCurrentVersionLoaded();
    if (_disposed) return;

    _state = _restoredIdleState();
    _initialized = true;
    _reschedulePeriodicCheck();
    _notifySafely();
  }

  UpdateCheckState _restoredIdleState() {
    if (!_enabled) return UpdateCheckState.idle;
    if (availableRelease != null) return UpdateCheckState.updateAvailable;
    if (_lastSeenRelease != null && _currentVersion != null) {
      return UpdateCheckState.upToDate;
    }
    return UpdateCheckState.idle;
  }

  Future<SharedPreferences?> _safeGetPrefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  Future<void> _ensureCurrentVersionLoaded() async {
    if (_currentVersion != null) return;
    try {
      _currentVersion = AppSemanticVersion.tryParse(await _loadAppVersion());
    } catch (_) {
      _currentVersion = null;
    }
  }

  Future<void> setEnabled(bool enabled) async {
    if (_disposed) return;
    if (_enabled == enabled && _initialized) return;
    _enabled = enabled;
    if (!enabled) {
      _checkEpoch++;
      _inFlightCheck = null;
      _inFlightHasManualCaller = false;
      _scheduledTimer?.cancel();
      _scheduledTimer = null;
      _state = UpdateCheckState.idle;
    } else {
      _state = _restoredIdleState();
      _reschedulePeriodicCheck();
    }
    _notifySafely();

    final p = _prefs ?? await _safeGetPrefs();
    _prefs = p;
    try {
      await p?.setBool(kUpdateCheckEnabledPref, enabled);
    } catch (_) {}

    if (!_disposed && enabled && _enabled && isCheckDue) {
      await checkIfDue();
    }
  }

  Future<void> dismissForVersion([AppSemanticVersion? version]) async {
    if (_disposed) return;
    final target = version ?? availableRelease?.version;
    if (target == null) return;
    _dismissedVersion = target.canonical;
    _notifySafely();

    final p = _prefs ?? await _safeGetPrefs();
    _prefs = p;
    try {
      await p?.setString(kUpdateDismissedVersionPref, target.canonical);
    } catch (_) {}
  }

  bool claimAnnouncementFor(AppSemanticVersion version) {
    final canonical = version.canonical;
    if (_announcedVersion == canonical) return false;
    _announcedVersion = canonical;
    return true;
  }

  /// Runs a silent automatic check when enabled and due (>= 24 hours).
  Future<UpdateCheckState> checkIfDue() async {
    if (_disposed) return _state;
    if (!_initialized) {
      await initialize();
      if (_disposed) return _state;
    }
    if (!_enabled || !isCheckDue) {
      _reschedulePeriodicCheck();
      return _state;
    }
    return _runCheck(manual: false);
  }

  /// Runs an explicit check from Settings > About, bypassing the 24-hour
  /// throttle while still refusing to contact GitHub when disabled.
  Future<UpdateCheckState> checkNow() async {
    if (_disposed) return _state;
    if (!_initialized) {
      await initialize();
      if (_disposed) return _state;
    }
    if (!_enabled) return _state;
    return _runCheck(manual: true);
  }

  Future<UpdateCheckState> _runCheck({required bool manual}) async {
    final existing = _inFlightCheck;
    if (existing != null) {
      if (manual) {
        _inFlightHasManualCaller = true;
        _state = UpdateCheckState.checking;
        _notifySafely();
      }
      return existing;
    }

    _inFlightHasManualCaller = manual;
    if (manual) {
      _state = UpdateCheckState.checking;
      _notifySafely();
    }

    final epoch = _checkEpoch;
    final future = _executeCheck(epoch);
    _inFlightCheck = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightCheck, future)) {
        _inFlightCheck = null;
        _inFlightHasManualCaller = false;
      }
      _reschedulePeriodicCheck();
    }
  }

  Future<UpdateCheckState> _executeCheck(int epoch) async {
    final attemptTime = _now().toUtc();
    await _ensureCurrentVersionLoaded();
    if (_disposed || !_enabled || epoch != _checkEpoch) return _state;

    // Reserve the 24-hour timestamp immediately for every actual attempt,
    // even if the user opts out while the request is in flight.
    await _recordLastCheckedAt(attemptTime);
    if (_disposed || !_enabled || epoch != _checkEpoch) return _state;

    final current = _currentVersion;
    if (current == null) {
      return _finishFailure(epoch);
    }

    final UpdateFeedResponse response;
    try {
      response = await _fetch(
        _feedUri,
        headers: const <String, String>{
          HttpHeaders.userAgentHeader: kUpdateUserAgent,
          HttpHeaders.acceptHeader: 'application/vnd.github+json',
        },
        timeout: kUpdateRequestTimeout,
      );
    } catch (_) {
      return _finishFailure(epoch);
    }

    if (_disposed || !_enabled || epoch != _checkEpoch) return _state;
    if (response.statusCode != HttpStatus.ok) {
      return _finishFailure(epoch);
    }

    final parsed = _parseReleasePayload(response.body);
    if (!parsed.valid) {
      return _finishFailure(epoch);
    }
    if (parsed.ignored) {
      _state = availableRelease != null
          ? UpdateCheckState.updateAvailable
          : UpdateCheckState.upToDate;
      _notifySafely();
      return _state;
    }

    final release = parsed.release!;
    _lastSeenRelease = release;
    await _persistLastSeenRelease(release);
    if (_disposed || !_enabled || epoch != _checkEpoch) return _state;

    _state = release.version > current
        ? UpdateCheckState.updateAvailable
        : UpdateCheckState.upToDate;
    _notifySafely();
    return _state;
  }

  UpdateCheckState _finishFailure(int epoch) {
    if (_disposed || !_enabled || epoch != _checkEpoch) return _state;
    if (_inFlightHasManualCaller) {
      _state = UpdateCheckState.failed;
      _notifySafely();
    }
    return _state;
  }

  Future<void> _recordLastCheckedAt(DateTime timestamp) async {
    _lastCheckedAt = timestamp;
    final p = _prefs ?? await _safeGetPrefs();
    _prefs = p;
    try {
      await p?.setInt(
        kUpdateLastCheckedAtPref,
        timestamp.millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  Future<void> _persistLastSeenRelease(AppUpdateRelease release) async {
    final p = _prefs ?? await _safeGetPrefs();
    _prefs = p;
    try {
      await p?.setString(kUpdateLastSeenReleasePref, release.toPrefJson());
    } catch (_) {}
  }

  void _reschedulePeriodicCheck() {
    _scheduledTimer?.cancel();
    _scheduledTimer = null;
    if (_disposed || !_schedulePeriodicChecks || !_enabled) return;

    Duration delay = kUpdateCheckInterval;
    final last = _lastCheckedAt;
    if (last != null) {
      final elapsed = _now().toUtc().difference(last);
      if (!elapsed.isNegative && elapsed < kUpdateCheckInterval) {
        delay = kUpdateCheckInterval - elapsed;
      }
    }
    if (delay < const Duration(seconds: 1)) {
      delay = const Duration(seconds: 1);
    }
    _scheduledTimer = Timer(delay, () {
      if (!_disposed) unawaited(checkIfDue());
    });
  }

  void _notifySafely() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _scheduledTimer?.cancel();
    _scheduledTimer = null;
    super.dispose();
  }
}
