/// In-memory LRU cache of opened and pre-fetched sessions per host, so
/// switching back and forth between sessions renders immediately while the
/// live subscription refreshes in the background.
library;

import 'dart:math' as math;

import 'package:ahp_client/ahp_client.dart';

import 'hosts/open_hosts.dart';

/// Maximum number of pinned sessions pre-warmed in the background per host
/// so large pin lists never flood the WebSocket or exceed [SessionCache]
/// capacity.
const defaultMaxPinnedWarm = 10;

/// A cached snapshot of a session and its mirrored chats.
class CachedSession {
  /// Creates a [CachedSession].
  const CachedSession({
    required this.session,
    this.defaultChat,
    this.chats = const {},
  });

  /// The last mirrored session state.
  final SessionState session;

  /// The session's default chat URI, if known.
  final String? defaultChat;

  /// Mirrored chat states keyed by chat URI.
  final Map<String, ChatState> chats;
}

/// Which sessions changed during a [recordSessionCache] pass.
typedef SessionCacheDelta = ({Set<String> updated, Set<String> removed});

/// Holds the most recently read sessions for one host, up to [capacity],
/// dropping the least recently used when full.
class SessionCache {
  /// Creates an empty [SessionCache].
  SessionCache({this.capacity = 64});

  /// The most sessions kept.
  final int capacity;

  final _entries = <String, CachedSession>{};

  /// The number of cached sessions.
  int get length => _entries.length;

  /// Keys currently cached, ordered from least to most recently used.
  Iterable<String> get keys => _entries.keys;

  /// Whether [session] is currently cached.
  bool contains(String session) => _entries.containsKey(session);

  /// Returns the cached entry for [session] without changing its recency.
  CachedSession? peek(String session) => _entries[session];

  /// Returns the cached entry for [session] and marks it most recently used.
  CachedSession? operator [](String session) {
    final entry = _entries.remove(session);
    if (entry != null) _entries[session] = entry;
    return entry;
  }

  /// Stores [entry] for [session] as most recently used, evicting the least
  /// recently used entries if [length] exceeds [capacity]. Returns any evicted
  /// session keys.
  List<String> remember(String session, CachedSession entry) {
    if (capacity <= 0) return const [];
    _entries
      ..remove(session)
      ..[session] = entry;
    final evicted = <String>[];
    while (_entries.length > capacity) {
      final oldest = _entries.keys.first;
      _entries.remove(oldest);
      evicted.add(oldest);
    }
    return evicted;
  }

  /// Removes [session] from the cache, if present.
  void remove(String session) => _entries.remove(session);

  /// Drops all cached sessions.
  void clear() => _entries.clear();
}

/// Updates [cache] from the transition [previous] -> [next] and returns the
/// session URIs updated or removed.
SessionCacheDelta recordSessionCache(
  SessionCache cache,
  HostState previous,
  HostState next,
) {
  final updated = <String>{};
  final removed = <String>{};
  if (!identical(previous.missingChannels, next.missingChannels)) {
    for (final channel in next.missingChannels) {
      if (!previous.missingChannels.contains(channel) &&
          cache.contains(channel)) {
        cache.remove(channel);
        removed.add(channel);
      }
    }
  }
  if (next.status == ConnectionStatus.connected &&
      !identical(previous.sessions, next.sessions)) {
    for (final session in previous.sessions.keys) {
      if (!next.sessions.containsKey(session) && cache.contains(session)) {
        cache.remove(session);
        removed.add(session);
      }
    }
  }
  if (identical(previous.sessionChannels, next.sessionChannels) &&
      identical(previous.chatChannels, next.chatChannels)) {
    return (updated: updated, removed: removed);
  }
  for (final MapEntry(key: sessionUri, value: mirror)
      in next.sessionChannels.entries) {
    final sessionState = mirror.state;
    final defaultChat = defaultChatOf(sessionState);
    final existing = cache.peek(sessionUri);
    final chats = Map<String, ChatState>.of(existing?.chats ?? const {});
    final knownChatUris = <String>{
      ?defaultChat,
      for (final chat in sessionState.chats) chat.resource,
    };
    for (final chatUri in knownChatUris) {
      if (next.chatChannels[chatUri]?.state case final chatState?) {
        chats[chatUri] = chatState;
      }
    }
    if (existing != null &&
        identical(existing.session, sessionState) &&
        existing.defaultChat == defaultChat &&
        _sameChatStates(existing.chats, chats)) {
      continue;
    }
    final evicted = cache.remember(
      sessionUri,
      CachedSession(
        session: sessionState,
        defaultChat: defaultChat,
        chats: Map.unmodifiable(chats),
      ),
    );
    updated.add(sessionUri);
    removed
      ..remove(sessionUri)
      ..addAll(evicted);
  }
  return (updated: updated, removed: removed);
}

bool _sameChatStates(Map<String, ChatState> a, Map<String, ChatState> b) {
  if (a.length != b.length) return false;
  for (final MapEntry(key: key, value: value) in b.entries) {
    if (!identical(a[key], value)) return false;
  }
  return true;
}

/// Returns the non-archived pinned sessions on [host] that exist in [state]'s
/// catalogue, are not already cached, mirrored, missing, or already
/// [attempted], ordered by most recently modified first and capped to
/// `min(maxWarm, cache.capacity)`.
List<String> pinnedSessionsToWarm({
  required String host,
  required Set<SessionRef> pinned,
  required HostState state,
  required SessionCache cache,
  Set<String> attempted = const {},
  int maxWarm = defaultMaxPinnedWarm,
}) {
  final limit = math.min(maxWarm, cache.capacity);
  if (limit <= 0) return const [];
  final candidates = <SessionSummary>[
    for (final ref in pinned)
      if (ref.host == host &&
          !state.missingChannels.contains(ref.session) &&
          !cache.contains(ref.session) &&
          !state.sessionChannels.containsKey(ref.session) &&
          !attempted.contains(ref.session))
        if (state.sessions[ref.session] case final summary?
            when !summary.status.isArchivedFlag)
          summary,
  ];
  candidates.sort((a, b) {
    final byDate = b.modifiedAt.compareTo(a.modifiedAt);
    return byDate != 0 ? byDate : a.resource.compareTo(b.resource);
  });
  final count = math.min(limit, candidates.length);
  return [for (var i = 0; i < count; i++) candidates[i].resource];
}

/// Encodes a [CachedSession] as a JSON-serializable map for disk persistence.
JsonMap encodeCachedSession(CachedSession cached) => {
  'session': cached.session.toJson(),
  if (cached.defaultChat != null) 'defaultChat': cached.defaultChat,
  'chats': {
    for (final MapEntry(:key, :value) in cached.chats.entries)
      key: value.toJson(),
  },
};

/// Decodes a [CachedSession] from [raw], returning `null` if corrupt or
/// incompatible with the current schema.
CachedSession? decodeCachedSession(Object? raw) {
  if (raw is! Map) return null;
  final sessionRaw = raw['session'];
  if (sessionRaw is! Map) return null;
  try {
    final session = SessionState.fromJson(
      Map<String, Object?>.from(sessionRaw),
    );
    final defaultChat = raw['defaultChat'] is String
        ? raw['defaultChat']! as String
        : defaultChatOf(session);
    final chats = <String, ChatState>{};
    if (raw['chats'] case final Map<Object?, Object?> rawChats) {
      for (final MapEntry(:key, :value) in rawChats.entries) {
        if (key is! String || value is! Map) continue;
        try {
          chats[key] = ChatState.fromJson(Map<String, Object?>.from(value));
        } on Object {
          // Skip malformed chat entries instead of discarding the whole session.
        }
      }
    }
    return CachedSession(
      session: session,
      defaultChat: defaultChat,
      chats: Map.unmodifiable(chats),
    );
  } on Object {
    return null;
  }
}

/// Encodes a [SessionCatalogue] as a JSON-serializable list of summaries.
List<JsonMap> encodeCatalogue(SessionCatalogue catalogue) => [
  for (final summary in catalogue.values) summary.toJson(),
];

/// Decodes a [SessionCatalogue] from [raw], skipping malformed entries.
SessionCatalogue decodeCatalogue(Object? raw) {
  if (raw is! List) return emptyCatalogue;
  final summaries = <SessionSummary>[];
  for (final item in raw) {
    if (item is! Map) continue;
    try {
      summaries.add(SessionSummary.fromJson(Map<String, Object?>.from(item)));
    } on Object {
      // Ignore corrupt or incompatible summary entries.
    }
  }
  return catalogueFromSummaries(summaries);
}
