/// Per-chat title overrides kept on this device with [prefsStoreProvider].
/// AHP 1.0.0 has no client-dispatchable action to rename an individual chat
/// (`session/titleChanged` renames the session), so chat renames are stored
/// locally.
library;

import 'dart:convert';

import 'package:ahp_client/ahp_client.dart';

/// Identifies a chat on a specific host.
typedef ChatRef = ({String host, String chat});

/// The `PrefsStore` key chat title overrides are kept under
/// ([encodeChatTitles]).
const chatTitlesKey = 'chat_titles';

/// The title to show for [chat] on [host]: the local override if set, else
/// [ChatSummary.title].
String displayChatTitle(
  ChatSummary chat, {
  required String host,
  required Map<ChatRef, String> overrides,
}) => overrides[(host: host, chat: chat.resource)] ?? chat.title;

/// The trimmed new title when [typed] is non-empty and differs from
/// [current], or null when nothing should change.
String? normalizedChatTitle(String current, String typed) {
  final title = typed.trim();
  if (title.isEmpty || title == current) return null;
  return title;
}

/// [titles] with [ref] set to [title] (trimmed), or removed when [title] is
/// null or empty after trimming.
Map<ChatRef, String> withChatTitle(
  Map<ChatRef, String> titles,
  ChatRef ref,
  String? title,
) {
  final trimmed = title?.trim();
  if (trimmed == null || trimmed.isEmpty) {
    if (!titles.containsKey(ref)) return titles;
    return {
      for (final entry in titles.entries)
        if (entry.key != ref) entry.key: entry.value,
    };
  }
  return {...titles, ref: trimmed};
}

/// Encodes [titles] as a JSON list of `{host, chat, title}` objects.
String encodeChatTitles(Map<ChatRef, String> titles) => jsonEncode([
  for (final entry in titles.entries)
    {'host': entry.key.host, 'chat': entry.key.chat, 'title': entry.value},
]);

/// Decodes [encodeChatTitles] output, skipping malformed or empty entries.
Map<ChatRef, String> decodeChatTitles(String? text) {
  if (text == null || text.isEmpty) return const {};
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException {
    return const {};
  }
  if (json is! List) return const {};
  return {
    for (final item in json)
      if (item
          case {
            'host': final String host,
            'chat': final String chat,
            'title': final String title,
          }
          when title.trim().isNotEmpty)
        (host: host, chat: chat): title.trim(),
  };
}
