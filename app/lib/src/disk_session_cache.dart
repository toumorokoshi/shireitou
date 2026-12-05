/// Best-effort disk persistence for each host's [SessionCatalogue] and
/// [SessionCache], so the sidebar and recently opened sessions remain readable
/// across app restarts and while offline or reconnecting.
library;

import 'package:ahp_client/ahp_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'disk_session_cache_web.dart'
    if (dart.library.io) 'disk_session_cache_io.dart';
import 'session_cache.dart';

/// Current schema version stored in on-disk cache files.
const diskCacheVersion = 1;

/// Persistent backing store for a host's session catalogue and cached sessions.
abstract interface class SessionDiskCache {
  /// Loads the last persisted session catalogue for [hostKey], or
  /// [emptyCatalogue] if none exists or the file cannot be read.
  Future<SessionCatalogue> loadCatalogue(String hostKey);

  /// Persists [catalogue] for [hostKey].
  Future<void> saveCatalogue(String hostKey, SessionCatalogue catalogue);

  /// Loads up to [limit] persisted [CachedSession]s for [hostKey], ordered
  /// from oldest to most recently written so inserting them into a
  /// [SessionCache] preserves recency.
  Future<List<MapEntry<String, CachedSession>>> loadSessions(
    String hostKey, {
    int limit = 64,
  });

  /// Persists [cached] for [sessionUri] under [hostKey].
  Future<void> saveSession(
    String hostKey,
    String sessionUri,
    CachedSession cached,
  );

  /// Removes any persisted snapshot for [sessionUri] under [hostKey].
  Future<void> removeSession(String hostKey, String sessionUri);

  /// Removes all persisted cache data for [hostKey].
  Future<void> clearHost(String hostKey);
}

/// A [SessionDiskCache] that stores nothing (used on web and as a lightweight
/// test stub).
class NoopSessionDiskCache implements SessionDiskCache {
  /// Creates a [NoopSessionDiskCache].
  const NoopSessionDiskCache();

  @override
  Future<SessionCatalogue> loadCatalogue(String hostKey) async =>
      emptyCatalogue;

  @override
  Future<void> saveCatalogue(
    String hostKey,
    SessionCatalogue catalogue,
  ) async {}

  @override
  Future<List<MapEntry<String, CachedSession>>> loadSessions(
    String hostKey, {
    int limit = 64,
  }) async => const [];

  @override
  Future<void> saveSession(
    String hostKey,
    String sessionUri,
    CachedSession cached,
  ) async {}

  @override
  Future<void> removeSession(String hostKey, String sessionUri) async {}

  @override
  Future<void> clearHost(String hostKey) async {}
}

/// An in-memory [SessionDiskCache] for tests.
class MemorySessionDiskCache implements SessionDiskCache {
  final _catalogues = <String, List<JsonMap>>{};
  final _sessions = <String, Map<String, JsonMap>>{};

  @override
  Future<SessionCatalogue> loadCatalogue(String hostKey) async =>
      decodeCatalogue(_catalogues[hostKey]);

  @override
  Future<void> saveCatalogue(String hostKey, SessionCatalogue catalogue) async {
    _catalogues[hostKey] = encodeCatalogue(catalogue);
  }

  @override
  Future<List<MapEntry<String, CachedSession>>> loadSessions(
    String hostKey, {
    int limit = 64,
  }) async {
    final map = _sessions[hostKey];
    if (map == null || map.isEmpty) return const [];
    final entries = <MapEntry<String, CachedSession>>[];
    for (final MapEntry(:key, :value) in map.entries) {
      final decoded = decodeCachedSession(value);
      if (decoded != null) entries.add(MapEntry(key, decoded));
    }
    if (entries.length <= limit) return entries;
    return entries.sublist(entries.length - limit);
  }

  @override
  Future<void> saveSession(
    String hostKey,
    String sessionUri,
    CachedSession cached,
  ) async {
    final map = _sessions.putIfAbsent(hostKey, () => <String, JsonMap>{});
    map
      ..remove(sessionUri)
      ..[sessionUri] = encodeCachedSession(cached);
  }

  @override
  Future<void> removeSession(String hostKey, String sessionUri) async {
    _sessions[hostKey]?.remove(sessionUri);
  }

  @override
  Future<void> clearHost(String hostKey) async {
    _catalogues.remove(hostKey);
    _sessions.remove(hostKey);
  }
}

/// Deterministic, filename-safe 16-hex-character key derived from [input]
/// using two independent 32-bit FNV-1a passes (safe across native and JS).
String diskCacheKey(String input) {
  var h1 = 0x811c9dc5;
  var h2 = 0x050c5d1f;
  for (var i = 0; i < input.length; i++) {
    final unit = input.codeUnitAt(i);
    h1 = ((h1 ^ unit) * 0x01000193) & 0xffffffff;
    h2 = ((h2 ^ (unit + i)) * 0x01000193) & 0xffffffff;
  }
  return '${h1.toRadixString(16).padLeft(8, '0')}'
      '${h2.toRadixString(16).padLeft(8, '0')}';
}

/// The platform [SessionDiskCache]. Tests can override this with
/// [NoopSessionDiskCache] or [MemorySessionDiskCache].
final sessionDiskCacheProvider = Provider<SessionDiskCache>(
  (_) => createPlatformSessionDiskCache(),
);
