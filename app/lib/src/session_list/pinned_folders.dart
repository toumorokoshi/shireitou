/// Pinned workspace folders: folders kept visible in the sidebar even
/// when they have no active sessions, stored on this device.
///
/// See `specs/agents-view.md`, "Sidebar tree".
library;

import 'package:ahp_client/ahp_client.dart';

import '../hosts/open_hosts.dart';
import 'folder_grouping.dart';

/// The `PrefsStore` key the pinned folder ids are kept under.
const pinnedFoldersKey = 'pinned_folders';

/// The id of a folder on [host] at normalized [path], matching
/// [FolderGroup.id].
String folderId(String host, String path) => '$host|$path';

/// Splits a [FolderGroup.id] into `(host, path)`, or returns null when
/// [id] has no separator or an empty path.
({String host, String path})? parseFolderId(String id) {
  final sep = id.indexOf('|');
  if (sep < 0) return null;
  final host = id.substring(0, sep);
  final path = id.substring(sep + 1);
  if (path.isEmpty) return null;
  return (host: host, path: path);
}

/// [pinned] with [id] added at the end ([isPinned] true) or removed.
List<String> withPinnedFolder(
  List<String> pinned,
  String id, {
  required bool isPinned,
}) => isPinned
    ? (pinned.contains(id) ? pinned : [...pinned, id])
    : [
        for (final p in pinned)
          if (p != id) p,
      ];

SessionSummary? _latestInFolder(
  Iterable<HostSession> sessions,
  String host,
  String path,
) {
  SessionSummary? latest;
  for (final s in sessions) {
    if (s.host != host || folderKeyOf(s.summary) != path) continue;
    if (latest == null ||
        s.summary.modifiedAt.compareTo(latest.modifiedAt) > 0) {
      latest = s.summary;
    }
  }
  return latest;
}

/// Merges [pinnedIds] into [groups] so every pinned folder on a host in
/// [openHosts] (and matching [hostFilter] when set) is listed even when
/// it has no sessions in [groups].
///
/// Metadata (`repo`, `branch`, `project`) for an empty pinned folder is
/// taken from the most recent session in [allSessions] for that
/// `(host, path)` when available.
///
/// Pinned folders appear first in [pinnedIds] order, followed by the
/// unpinned folders in [groups] order (before `orderFolders` applies any
/// user-dragged order).
List<FolderGroup> withPinnedFolders(
  List<FolderGroup> groups,
  List<String> pinnedIds, {
  required Set<String> openHosts,
  String? hostFilter,
  Iterable<HostSession> allSessions = const [],
}) {
  if (pinnedIds.isEmpty) return groups;
  final pinnedSet = pinnedIds.toSet();
  final byId = {for (final g in groups) g.id: g};
  final pinned = <FolderGroup>[];
  for (final id in pinnedIds) {
    if (byId[id] case final existing?) {
      pinned.add(existing);
      continue;
    }
    final parsed = parseFolderId(id);
    if (parsed == null) continue;
    final (:host, :path) = parsed;
    if (!openHosts.contains(host)) continue;
    if (hostFilter != null && host != hostFilter) continue;
    final latest = _latestInFolder(allSessions, host, path);
    final info = latest == null
        ? (repo: null, branch: null)
        : worktreeInfoOf(latest);
    pinned.add(
      FolderGroup(
        host: host,
        key: path,
        label: folderLabelOf(path),
        path: path,
        sessions: const [],
        repo: info.repo,
        branch: info.branch,
        project: latest == null ? null : projectNameOf(latest),
      ),
    );
  }
  return [
    ...pinned,
    for (final g in groups)
      if (!pinnedSet.contains(g.id)) g,
  ];
}
