/// Pinned workspace folders: keeping projects visible in the sidebar even
/// when they have no active sessions, and pinning/unpinning from the
/// folder header and menu.
library;

import 'package:ahp_client/ahp_client.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shireitou/src/app.dart';
import 'package:shireitou/src/hosts/open_hosts.dart';
import 'package:shireitou/src/prefs.dart';
import 'package:shireitou/src/session_list/folder_grouping.dart';
import 'package:shireitou/src/session_list/folder_order.dart';
import 'package:shireitou/src/session_list/pinned_folders.dart';
import 'package:shireitou/src/session_list/session_tree.dart';

import 'fake_connection.dart';
import 'fixtures.dart';

Future<({MemoryPrefsStore prefs, FakeHostConnection connection})> _pump(
  WidgetTester tester, {
  List<SessionSummary> sessions = const [],
  Map<String, String> saved = const {},
}) async {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final prefs = MemoryPrefsStore(saved);
  final connection = FakeHostConnection(
    HostState(
      status: ConnectionStatus.connected,
      protocolVersion: '1.0.0',
      sessions: catalogueFromSummaries(sessions),
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...hostOverrides(connection: connection),
        prefsStoreProvider.overrideWithValue(prefs),
      ],
      child: const ShireitouApp(),
    ),
  );
  await tester.pumpAndSettle();
  return (prefs: prefs, connection: connection);
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('pure helpers', () {
    test('folderId and parseFolderId round-trip and reject invalid ids', () {
      final id = folderId('h', '/src/app');
      expect(id, 'h|/src/app');
      expect(parseFolderId(id), (host: 'h', path: '/src/app'));
      expect(parseFolderId('no-pipe'), isNull);
      expect(parseFolderId('h|'), isNull);
    });

    test('withPinnedFolder adds once and removes cleanly', () {
      final pinned = withPinnedFolder(const [], 'h|/src/a', isPinned: true);
      expect(pinned, ['h|/src/a']);
      expect(withPinnedFolder(pinned, 'h|/src/a', isPinned: true), [
        'h|/src/a',
      ]);
      expect(withPinnedFolder(pinned, 'h|/src/a', isPinned: false), isEmpty);
    });

    test(
      'withPinnedFolders synthesizes empty pinned folders on open hosts',
      () {
        final groups = groupHostSessions([
          HostSession(
            'h',
            session(
              'a',
              directory: 'file:///src/a',
              modifiedAt: '2026-10-03T00:00:00Z',
            ),
          ),
        ]);
        final archivedInB = HostSession(
          'h',
          session(
            'b',
            directory: 'file:///src/b',
            project: 'Repo',
            status: 64,
            modifiedAt: '2026-10-02T00:00:00Z',
          ),
        );
        final merged = withPinnedFolders(
          groups,
          ['h|/src/b', 'other|/src/c'],
          openHosts: {'h'},
          allSessions: [archivedInB],
        );
        expect([for (final g in merged) g.id], ['h|/src/b', 'h|/src/a']);
        expect(merged.first.sessions, isEmpty);
        expect(merged.first.label, 'b');
        expect(merged.first.project, 'Repo');
        expect(merged.first.repo, 'Repo');
      },
    );

    test('withPinnedFolders respects hostFilter', () {
      final merged = withPinnedFolders(
        const [],
        ['h1|/src/a', 'h2|/src/b'],
        openHosts: {'h1', 'h2'},
        hostFilter: 'h2',
      );
      expect([for (final g in merged) g.id], ['h2|/src/b']);
    });

    test('sidebarRows never marks empty pinned folders collapsed', () {
      final rows = sidebarRows(
        collapsed: {'h|/src/a'},
        folders: const [
          FolderGroup(
            host: 'h',
            key: '/src/a',
            label: 'a',
            path: '/src/a',
            sessions: [],
          ),
        ],
      );
      expect(rows, hasLength(1));
      expect((rows.single as FolderRow).collapsed, isFalse);
    });
  });

  group('widget', () {
    testWidgets('shows saved pinned folder even when host has no sessions', (
      tester,
    ) async {
      await _pump(
        tester,
        saved: {
          pinnedFoldersKey: encodeIds([folderId(testHost.key, '/src/empty')]),
        },
      );

      expect(find.text('empty'), findsOneWidget);
      expect(find.text(noSessionsText), findsNothing);
    });

    testWidgets(
      'pinning a folder keeps it visible after its sessions are archived, '
      'and unpinning hides it',
      (tester) async {
        final (:prefs, :connection) = await _pump(
          tester,
          sessions: [
            session(
              'a',
              directory: 'file:///src/proj',
              title: 'Active task',
              modifiedAt: '2026-10-05T00:00:00Z',
            ),
          ],
        );

        // Right-click folder header and pin it.
        await tester.tap(find.text('proj'), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Pin folder'));
        await tester.pumpAndSettle();

        expect(decodeIds(prefs.values[pinnedFoldersKey]), [
          folderId(testHost.key, '/src/proj'),
        ]);

        // Host archives its only session so the folder has no active sessions.
        connection.emit(
          HostState(
            status: ConnectionStatus.connected,
            protocolVersion: '1.0.0',
            sessions: catalogueFromSummaries([
              session(
                'a',
                directory: 'file:///src/proj',
                title: 'Active task',
                status: 64,
                modifiedAt: '2026-10-05T00:00:00Z',
              ),
            ]),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Active task'), findsNothing);
        expect(find.text('proj'), findsOneWidget);

        // Unpinning the now-empty folder removes it from the sidebar.
        await tester.tap(find.text('proj'), buttons: kSecondaryButton);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Unpin folder'));
        await tester.pumpAndSettle();

        expect(decodeIds(prefs.values[pinnedFoldersKey]), isEmpty);
        expect(find.text('proj'), findsNothing);
        expect(find.text(noMatchText), findsOneWidget);
      },
    );
  });
}
