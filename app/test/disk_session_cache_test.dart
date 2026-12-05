import 'dart:io';

import 'package:ahp_client/ahp_client.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shireitou/src/disk_session_cache.dart';
import 'package:shireitou/src/disk_session_cache_io.dart';
import 'package:shireitou/src/session_cache.dart';

import 'fixtures.dart';

CachedSession _cached(String uri, String reply) => CachedSession(
  session: SessionState.fromJson({
    'lifecycle': 'ready',
    'title': 'Session $uri',
    'status': 33,
    'provider': 'pi',
    'defaultChat': 'ahp-chat:/$uri',
    'chats': [
      {
        'resource': 'ahp-chat:/$uri',
        'title': 'Main',
        'status': 33,
        'modifiedAt': '2026-12-01T00:00:00Z',
      },
    ],
  }),
  defaultChat: 'ahp-chat:/$uri',
  chats: {
    'ahp-chat:/$uri': ChatState.fromJson({
      'resource': 'ahp-chat:/$uri',
      'title': 'Main',
      'status': 33,
      'modifiedAt': '2026-12-01T00:00:00Z',
      'turns': [
        {
          'id': 't1',
          'state': 'complete',
          'message': userMessage('Hi').toJson(),
          'responseParts': [
            {'kind': 'markdown', 'id': 'm1', 'content': reply},
          ],
        },
      ],
    }),
  },
);

void main() {
  test('diskCacheKey produces deterministic 16-char hex keys', () {
    final k1 = diskCacheKey('ws://100.100.254.7:38231');
    final k2 = diskCacheKey('ws://100.100.254.7:38231');
    final k3 = diskCacheKey('ws://100.100.254.7:38232');
    expect(k1, k2);
    expect(k1, hasLength(16));
    expect(k1, isNot(k3));
  });

  group('FileSessionDiskCache', () {
    late Directory tempDir;
    late FileSessionDiskCache disk;
    const hostKey = 'ws://host:38231';

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('shireitou_cache_test_');
      disk = FileSessionDiskCache(rootDirectory: () async => tempDir);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('persists and loads session catalogue', () async {
      final catalogue = catalogueFromSummaries([
        session('1', title: 'First'),
        session('2', title: 'Second'),
      ]);
      await disk.saveCatalogue(hostKey, catalogue);

      final loaded = await disk.loadCatalogue(hostKey);
      expect(loaded.keys, containsAll(['pi:/1', 'pi:/2']));
      expect(loaded['pi:/1']!.title, 'First');
    });

    test('persists, removes, and clears cached sessions', () async {
      await disk.saveSession(hostKey, 'pi:/1', _cached('1', 'Reply one'));
      await disk.saveSession(hostKey, 'pi:/2', _cached('2', 'Reply two'));

      final loaded = await disk.loadSessions(hostKey);
      final byUri = {for (final e in loaded) e.key: e.value};
      expect(byUri.keys, containsAll(['pi:/1', 'pi:/2']));
      expect(byUri['pi:/1']!.session.title, 'Session 1');
      expect(
        byUri['pi:/2']!.chats['ahp-chat:/2']!.turns.single.responseParts.length,
        1,
      );

      await disk.removeSession(hostKey, 'pi:/1');
      final afterRemove = await disk.loadSessions(hostKey);
      expect(afterRemove.map((e) => e.key), ['pi:/2']);

      await disk.clearHost(hostKey);
      expect(await disk.loadCatalogue(hostKey), isEmpty);
      expect(await disk.loadSessions(hostKey), isEmpty);
    });

    test('ignores corrupt catalogue and session files safely', () async {
      final hostDir = Directory(p.join(tempDir.path, diskCacheKey(hostKey)));
      final sessionsDir = Directory(p.join(hostDir.path, 'sessions'));
      await sessionsDir.create(recursive: true);
      await File(p.join(hostDir.path, 'catalogue.json')).writeAsString('{bad');
      await File(p.join(sessionsDir.path, 'corrupt.json')).writeAsString('not');

      expect(await disk.loadCatalogue(hostKey), isEmpty);
      expect(await disk.loadSessions(hostKey), isEmpty);
    });
  });

  test('MemorySessionDiskCache respects limit and recency', () async {
    final mem = MemorySessionDiskCache();
    await mem.saveSession('h', 'pi:/1', _cached('1', 'r1'));
    await mem.saveSession('h', 'pi:/2', _cached('2', 'r2'));
    await mem.saveSession('h', 'pi:/3', _cached('3', 'r3'));

    final limited = await mem.loadSessions('h', limit: 2);
    expect(limited.map((e) => e.key), ['pi:/2', 'pi:/3']);
  });
}
