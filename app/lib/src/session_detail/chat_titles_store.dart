/// Local chat title overrides, kept on this device with
/// [prefsStoreProvider].
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../prefs.dart';
import 'chat_titles.dart';

/// Custom titles for individual chats, keyed by host and chat URI.
final chatTitlesProvider = NotifierProvider<ChatTitles, Map<ChatRef, String>>(
  ChatTitles.new,
);

/// Loads, updates and persists custom chat titles.
class ChatTitles extends Notifier<Map<ChatRef, String>> {
  Future<void>? _loading;

  @override
  Map<ChatRef, String> build() {
    _loading = _load();
    return const {};
  }

  Future<void> _load() async {
    state = decodeChatTitles(
      await ref.read(prefsStoreProvider).read(chatTitlesKey),
    );
  }

  /// Sets [chat]'s local title to [title] (or clears it when null/empty).
  Future<void> rename(ChatRef chat, String? title) async {
    await _loading;
    state = withChatTitle(state, chat, title);
    await ref
        .read(prefsStoreProvider)
        .write(chatTitlesKey, encodeChatTitles(state));
  }
}
