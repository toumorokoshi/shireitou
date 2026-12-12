/// Native file-backed [SessionDiskCache] implementation.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:ahp_client/ahp_client.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'disk_session_cache.dart';
import 'session_cache.dart';

final _log = Logger('disk_session_cache');

/// Creates the native file-backed [SessionDiskCache].
SessionDiskCache createPlatformSessionDiskCache() => FileSessionDiskCache();

/// File-backed [SessionDiskCache] storing JSON snapshots under a cache root
/// directory, one folder per host.
class FileSessionDiskCache implements SessionDiskCache {
  /// Creates a [FileSessionDiskCache]. When [rootDirectory] is omitted, uses
  /// `getApplicationCacheDirectory()/shireitou_session_cache`.
  FileSessionDiskCache({Future<Directory> Function()? rootDirectory})
    : _rootDirectory = rootDirectory ?? _defaultRootDirectory;

  final Future<Directory> Function() _rootDirectory;

  static Future<Directory> _defaultRootDirectory() async {
    final base = await getApplicationCacheDirectory();
    return Directory(p.join(base.path, 'shireitou_session_cache'));
  }

  Future<Directory> _hostDir(String hostKey) async {
    final root = await _rootDirectory();
    return Directory(p.join(root.path, diskCacheKey(hostKey)));
  }

  Future<File> _catalogueFile(String hostKey) async {
    final dir = await _hostDir(hostKey);
    return File(p.join(dir.path, 'catalogue.json'));
  }

  Future<Directory> _sessionsDir(String hostKey) async {
    final dir = await _hostDir(hostKey);
    return Directory(p.join(dir.path, 'sessions'));
  }

  Future<File> _sessionFile(String hostKey, String sessionUri) async {
    final dir = await _sessionsDir(hostKey);
    return File(p.join(dir.path, '${diskCacheKey(sessionUri)}.json'));
  }

  Future<void> _atomicWrite(File target, String contents) async {
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(contents, flush: true);
    await tmp.rename(target.path);
  }

  @override
  Future<SessionCatalogue> loadCatalogue(String hostKey) async {
    try {
      final file = await _catalogueFile(hostKey);
      if (!await file.exists()) return emptyCatalogue;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map || decoded['version'] != diskCacheVersion) {
        return emptyCatalogue;
      }
      return decodeCatalogue(decoded['sessions']);
    } on Object catch (error) {
      _log.fine('could not load cached catalogue for $hostKey: $error');
      return emptyCatalogue;
    }
  }

  @override
  Future<void> saveCatalogue(String hostKey, SessionCatalogue catalogue) async {
    try {
      final file = await _catalogueFile(hostKey);
      final encoded = encodeCatalogue(catalogue);
      final payload = await Isolate.run(
        () => jsonEncode({'version': diskCacheVersion, 'sessions': encoded}),
      );
      await _atomicWrite(file, payload);
    } on Object catch (error) {
      _log.fine('could not save cached catalogue for $hostKey: $error');
    }
  }

  @override
  Future<List<MapEntry<String, CachedSession>>> loadSessions(
    String hostKey, {
    int limit = 64,
  }) async {
    try {
      final dir = await _sessionsDir(hostKey);
      if (!await dir.exists()) return const [];
      final files = <(File, DateTime)>[];
      await for (final entity in dir.list()) {
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        try {
          final stat = await entity.stat();
          files.add((entity, stat.modified));
        } on Object {
          // Ignore files removed concurrently.
        }
      }
      // Oldest first so inserting sequentially into SessionCache keeps newest
      // entries as most recently used.
      files.sort((a, b) => a.$2.compareTo(b.$2));
      final slice = files.length > limit
          ? files.sublist(files.length - limit)
          : files;
      final entries = <MapEntry<String, CachedSession>>[];
      for (final (file, _) in slice) {
        try {
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is! Map || decoded['version'] != diskCacheVersion) {
            continue;
          }
          final uri = decoded['uri'];
          if (uri is! String || uri.isEmpty) continue;
          final session = decodeCachedSession(decoded['entry']);
          if (session != null) entries.add(MapEntry(uri, session));
        } on Object {
          // Skip corrupt individual session files.
        }
      }
      return entries;
    } on Object catch (error) {
      _log.fine('could not load cached sessions for $hostKey: $error');
      return const [];
    }
  }

  @override
  Future<void> saveSession(
    String hostKey,
    String sessionUri,
    CachedSession cached,
  ) async {
    try {
      final file = await _sessionFile(hostKey, sessionUri);
      final encoded = encodeCachedSession(cached);
      final payload = await Isolate.run(
        () => jsonEncode({
          'version': diskCacheVersion,
          'uri': sessionUri,
          'entry': encoded,
        }),
      );
      await _atomicWrite(file, payload);
    } on Object catch (error) {
      _log.fine('could not save cached session $sessionUri: $error');
    }
  }

  @override
  Future<void> removeSession(String hostKey, String sessionUri) async {
    try {
      final file = await _sessionFile(hostKey, sessionUri);
      if (await file.exists()) await file.delete();
    } on Object catch (error) {
      _log.fine('could not remove cached session $sessionUri: $error');
    }
  }

  @override
  Future<void> clearHost(String hostKey) async {
    try {
      final dir = await _hostDir(hostKey);
      if (await dir.exists()) await dir.delete(recursive: true);
    } on Object catch (error) {
      _log.fine('could not clear disk cache for $hostKey: $error');
    }
  }
}
