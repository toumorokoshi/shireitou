/// The chat switcher for sessions with several chats (AV-069): side chats,
/// forks and subagents, in the session's catalogue order, which movable
/// chats can change (`moveChat`, 1.0.0).
library;

import 'dart:async';

import 'package:ahp_client/ahp_client.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

/// The chats of [session] the user can open, in catalogue order: every
/// chat but hidden internal workers.
List<ChatSummary> switchableChats(SessionState? session) => [
  for (final chat in session?.chats ?? const <ChatSummary>[])
    if (chat.interactivity != ChatInteractivity.hidden) chat,
];

/// Where to move [chat] so it ends up [delta] places later (negative:
/// earlier) among [session]'s chats, or null when it cannot move that far.
/// The destination names the chat to place it after, or none for the
/// start of the catalogue.
ChatMoveToSessionDestination? chatMoveDestination(
  String sessionUri,
  SessionState session,
  String chat,
  int delta,
) {
  final order = [for (final c in session.chats) c.resource];
  final from = order.indexOf(chat);
  final to = from + delta;
  if (from < 0 || delta == 0 || to < 0 || to >= order.length) return null;
  order.removeAt(from);
  return ChatMoveToSessionDestination(
    session: sessionUri,
    after: to == 0 ? null : order[to - 1],
  );
}

/// An icon for how [chat] came to be.
IconData chatOriginIcon(ChatSummary chat) => switch (chat.origin) {
  ChatOriginTool() => Icons.smart_toy_outlined,
  ChatOriginSideChat() => Icons.forum_outlined,
  ChatOriginFork() => Icons.call_split,
  _ => Icons.chat_bubble_outline,
};

/// Moves a chat by an offset among the session's chats.
typedef MoveChat = void Function(String chat, int delta);

/// Detaches a chat into a new session (`moveChat` with `newSession`).
typedef DetachChat = void Function(String chat);

/// Renames a chat whose current displayed title is [currentTitle].
typedef RenameChat = void Function(String chat, String currentTitle);

/// Chips for the session's chats; the open one is selected. Double-clicking
/// or right-clicking a chip renames it when [onRename] is set. A movable
/// open chat has a menu to move it (when [onMove] or [onDetach] is set).
class ChatSwitcher extends StatelessWidget {
  /// Creates a [ChatSwitcher] for [chats] (at least two).
  const ChatSwitcher({
    super.key,
    required this.chats,
    required this.selected,
    required this.onSelect,
    this.onRename,
    this.onMove,
    this.onDetach,
  });

  /// The chats, in order.
  final List<ChatSummary> chats;

  /// The open chat.
  final String? selected;

  /// Opens a chat.
  final ValueChanged<String> onSelect;

  /// Renames a chat; null when renaming is disabled.
  final RenameChat? onRename;

  /// Moves a chat; null when the host cannot move chats (0.9.0).
  final MoveChat? onMove;

  /// Detaches a movable chat into a new session; null when the host
  /// cannot move chats (0.9.0).
  final DetachChat? onDetach;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = chats.where((c) => c.resource == selected).firstOrNull;
    final index = current == null ? -1 : chats.indexOf(current);
    final onRename = this.onRename;
    final onMove = this.onMove;
    final onDetach = this.onDetach;
    final movable = current != null && (current.movable ?? false);
    final hasActions =
        movable &&
        ((onMove != null && (index > 0 || index < chats.length - 1)) ||
            onDetach != null);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < chats.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: _ChatChip(
                        chat: chats[i],
                        selected: chats[i].resource == selected,
                        onSelect: () => onSelect(chats[i].resource),
                        onRename: onRename == null
                            ? null
                            : () => onRename(chats[i].resource, chats[i].title),
                        onMoveLeft:
                            onMove != null &&
                                (chats[i].movable ?? false) &&
                                i > 0
                            ? () => onMove(chats[i].resource, -1)
                            : null,
                        onMoveRight:
                            onMove != null &&
                                (chats[i].movable ?? false) &&
                                i < chats.length - 1
                            ? () => onMove(chats[i].resource, 1)
                            : null,
                        onDetach:
                            onDetach != null && (chats[i].movable ?? false)
                            ? () => onDetach(chats[i].resource)
                            : null,
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (hasActions)
            PopupMenuButton<VoidCallback>(
              tooltip: 'Chat actions',
              icon: Icon(Icons.more_horiz, color: theme.colorScheme.onSurface),
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                if (onRename != null)
                  PopupMenuItem(
                    value: () => onRename(current.resource, current.title),
                    child: const Text('Rename…'),
                  ),
                if (onMove != null && index > 0)
                  PopupMenuItem(
                    value: () => onMove(current.resource, -1),
                    child: const Text('Move left'),
                  ),
                if (onMove != null && index < chats.length - 1)
                  PopupMenuItem(
                    value: () => onMove(current.resource, 1),
                    child: const Text('Move right'),
                  ),
                if (onDetach != null)
                  PopupMenuItem(
                    value: () => onDetach(current.resource),
                    child: const Text('Detach to new session'),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _ChatChip extends StatefulWidget {
  const _ChatChip({
    required this.chat,
    required this.selected,
    required this.onSelect,
    this.onRename,
    this.onMoveLeft,
    this.onMoveRight,
    this.onDetach,
  });

  final ChatSummary chat;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback? onRename;
  final VoidCallback? onMoveLeft;
  final VoidCallback? onMoveRight;
  final VoidCallback? onDetach;

  @override
  State<_ChatChip> createState() => _ChatChipState();
}

class _ChatChipState extends State<_ChatChip> {
  bool _doubleTapArmed = false;
  Timer? _doubleTapTimer;

  @override
  void dispose() {
    _doubleTapTimer?.cancel();
    super.dispose();
  }

  void _handleSelected(bool _) {
    if (widget.onRename case final rename? when _doubleTapArmed) {
      _doubleTapTimer?.cancel();
      _doubleTapArmed = false;
      rename();
      return;
    }
    if (widget.onRename != null) {
      _doubleTapTimer?.cancel();
      _doubleTapArmed = true;
      _doubleTapTimer = Timer(kDoubleTapTimeout, () {
        _doubleTapArmed = false;
      });
    }
    widget.onSelect();
  }

  Future<void> _showMenu(BuildContext context, Offset position) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final action = await showMenu<VoidCallback>(
      context: context,
      position: RelativeRect.fromRect(
        position & Size.zero,
        Offset.zero & overlay.size,
      ),
      items: [
        if (widget.onRename case final rename?)
          PopupMenuItem(value: rename, child: const Text('Rename…')),
        if (widget.onMoveLeft case final moveLeft?)
          PopupMenuItem(value: moveLeft, child: const Text('Move left')),
        if (widget.onMoveRight case final moveRight?)
          PopupMenuItem(value: moveRight, child: const Text('Move right')),
        if (widget.onDetach case final detach?)
          PopupMenuItem(
            value: detach,
            child: const Text('Detach to new session'),
          ),
      ],
    );
    action?.call();
  }

  @override
  Widget build(BuildContext context) {
    final chat = widget.chat;
    final hasMenu =
        widget.onRename != null ||
        widget.onMoveLeft != null ||
        widget.onMoveRight != null ||
        widget.onDetach != null;
    final chip = ChoiceChip(
      avatar: Icon(
        chat.status.isInputNeeded
            ? Icons.front_hand_outlined
            : chat.status.isInProgress
            ? Icons.more_horiz
            : chatOriginIcon(chat),
        size: 16,
      ),
      label: Text(
        [
          chat.title,
          if (chat.interactivity == ChatInteractivity.readOnly) '(read-only)',
        ].join(' '),
      ),
      selected: widget.selected,
      onSelected: _handleSelected,
    );
    return Semantics(
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Rename'): ?widget.onRename,
      },
      child: GestureDetector(
        onSecondaryTapUp: hasMenu
            ? (details) => _showMenu(context, details.globalPosition)
            : null,
        onLongPressStart: hasMenu
            ? (details) => _showMenu(context, details.globalPosition)
            : null,
        child: chip,
      ),
    );
  }
}
