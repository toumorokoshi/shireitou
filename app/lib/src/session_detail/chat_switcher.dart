/// The chat switcher for sessions with several chats (AV-069): main and side
/// chats as chips in catalogue order, interactive forks in a dropdown sorted
/// with active and most recently updated forks first, and read-only sub-agents
/// in a dropdown. Movable chats can change order or detach (`moveChat`, 1.0.0).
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

/// Whether [chat] is a read-only delegate / subagent chat.
bool isReadOnlyChat(ChatSummary chat) =>
    chat.interactivity == ChatInteractivity.readOnly;

/// Whether [chat] is an interactive forked chat.
bool isForkChat(ChatSummary chat) =>
    !isReadOnlyChat(chat) && chat.origin is ChatOriginFork;

/// Activity priority for sorting forks: 0 for needs input, 1 for in progress,
/// 2 otherwise.
int forkActivityRank(SessionStatus status) => status.isInputNeeded
    ? 0
    : status.isInProgress
    ? 1
    : 2;

/// Primary interactive (non-fork, non-read-only) chats in [chats], preserving
/// catalogue order.
List<ChatSummary> interactiveChats(List<ChatSummary> chats) => [
  for (final chat in chats)
    if (!isReadOnlyChat(chat) && !isForkChat(chat)) chat,
];

/// Interactive forked chats in [chats], sorted with active chats first
/// (`inputNeeded`, then `inProgress`), then newest / most recently updated
/// (`modifiedAt` descending), breaking ties by reverse catalogue order.
List<ChatSummary> forkChats(List<ChatSummary> chats) {
  final indexed = [
    for (var i = 0; i < chats.length; i++)
      if (isForkChat(chats[i])) (index: i, chat: chats[i]),
  ];
  indexed.sort((a, b) {
    final byActivity = forkActivityRank(a.chat.status)
        .compareTo(forkActivityRank(b.chat.status));
    if (byActivity != 0) return byActivity;
    final byModified = b.chat.modifiedAt.compareTo(a.chat.modifiedAt);
    if (byModified != 0) return byModified;
    return b.index.compareTo(a.index);
  });
  return [for (final entry in indexed) entry.chat];
}

/// Read-only delegate / subagent chats in [chats], preserving catalogue order.
List<ChatSummary> readOnlyChats(List<ChatSummary> chats) => [
  for (final chat in chats)
    if (isReadOnlyChat(chat)) chat,
];

/// Status-aware icon for [chat] in the switcher or dropdown.
IconData chatStatusIcon(ChatSummary chat) => chat.status.isInputNeeded
    ? Icons.front_hand_outlined
    : chat.status.isInProgress
    ? Icons.more_horiz
    : chatOriginIcon(chat);

/// Icon for the forks dropdown button.
IconData forkDropdownIcon(List<ChatSummary> chats, ChatSummary? selected) {
  if (selected != null) return chatStatusIcon(selected);
  if (chats.any((c) => c.status.isInputNeeded)) {
    return Icons.front_hand_outlined;
  }
  if (chats.any((c) => c.status.isInProgress)) return Icons.more_horiz;
  return Icons.call_split;
}

/// Label for the forks dropdown button.
String forkDropdownLabel(List<ChatSummary> chats, ChatSummary? selected) =>
    selected != null ? selected.title : 'Forks (${chats.length})';

/// Icon for the read-only sub-agents dropdown button.
IconData readOnlyDropdownIcon(List<ChatSummary> chats, ChatSummary? selected) {
  if (selected != null) return chatStatusIcon(selected);
  if (chats.any((c) => c.status.isInputNeeded)) {
    return Icons.front_hand_outlined;
  }
  if (chats.any((c) => c.status.isInProgress)) return Icons.more_horiz;
  return Icons.smart_toy_outlined;
}

/// Label for the read-only sub-agents dropdown button.
String readOnlyDropdownLabel(List<ChatSummary> chats, ChatSummary? selected) =>
    selected != null
    ? '${selected.title} (read-only)'
    : 'Sub-agents (${chats.length})';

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
    final canMoveOrDetach =
        movable &&
        ((onMove != null && (index > 0 || index < chats.length - 1)) ||
            onDetach != null);
    final hasActions =
        canMoveOrDetach ||
        (current != null && isForkChat(current) && onRename != null);
    final interactive = interactiveChats(chats);
    final forks = forkChats(chats);
    final selectedFork = forks.where((c) => c.resource == selected).firstOrNull;
    final selectedForkIndex = selectedFork == null
        ? -1
        : chats.indexOf(selectedFork);
    final readOnly = readOnlyChats(chats);
    final selectedReadOnly = readOnly
        .where((c) => c.resource == selected)
        .firstOrNull;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final chat in interactive)
                    Builder(
                      builder: (context) {
                        final chatIndex = chats.indexOf(chat);
                        return Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: _ChatChip(
                            chat: chat,
                            selected: chat.resource == selected,
                            onSelect: () => onSelect(chat.resource),
                            onRename: onRename == null
                                ? null
                                : () => onRename(chat.resource, chat.title),
                            onMoveLeft:
                                onMove != null &&
                                    (chat.movable ?? false) &&
                                    chatIndex > 0
                                ? () => onMove(chat.resource, -1)
                                : null,
                            onMoveRight:
                                onMove != null &&
                                    (chat.movable ?? false) &&
                                    chatIndex < chats.length - 1
                                ? () => onMove(chat.resource, 1)
                                : null,
                            onDetach:
                                onDetach != null && (chat.movable ?? false)
                                ? () => onDetach(chat.resource)
                                : null,
                          ),
                        );
                      },
                    ),
                  if (forks.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: _ChatGroupDropdown(
                        tooltip: 'Forks',
                        icon: forkDropdownIcon(forks, selectedFork),
                        label: forkDropdownLabel(forks, selectedFork),
                        chats: forks,
                        selected: selectedFork,
                        itemLabel: (chat) => chat.title,
                        onSelect: onSelect,
                        onRename: selectedFork != null && onRename != null
                            ? () => onRename(
                                selectedFork.resource,
                                selectedFork.title,
                              )
                            : null,
                        onMoveLeft:
                            selectedFork != null &&
                                onMove != null &&
                                (selectedFork.movable ?? false) &&
                                selectedForkIndex > 0
                            ? () => onMove(selectedFork.resource, -1)
                            : null,
                        onMoveRight:
                            selectedFork != null &&
                                onMove != null &&
                                (selectedFork.movable ?? false) &&
                                selectedForkIndex < chats.length - 1
                            ? () => onMove(selectedFork.resource, 1)
                            : null,
                        onDetach:
                            selectedFork != null &&
                                onDetach != null &&
                                (selectedFork.movable ?? false)
                            ? () => onDetach(selectedFork.resource)
                            : null,
                      ),
                    ),
                  if (readOnly.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: _ChatGroupDropdown(
                        tooltip: 'Sub-agents',
                        icon: readOnlyDropdownIcon(readOnly, selectedReadOnly),
                        label: readOnlyDropdownLabel(
                          readOnly,
                          selectedReadOnly,
                        ),
                        chats: readOnly,
                        selected: selectedReadOnly,
                        itemLabel: (chat) => '${chat.title} (read-only)',
                        onSelect: onSelect,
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
                if (movable && onMove != null && index > 0)
                  PopupMenuItem(
                    value: () => onMove(current.resource, -1),
                    child: const Text('Move left'),
                  ),
                if (movable && onMove != null && index < chats.length - 1)
                  PopupMenuItem(
                    value: () => onMove(current.resource, 1),
                    child: const Text('Move right'),
                  ),
                if (movable && onDetach != null)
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

Future<void> _showChatContextMenu(
  BuildContext context,
  Offset position, {
  VoidCallback? onRename,
  VoidCallback? onMoveLeft,
  VoidCallback? onMoveRight,
  VoidCallback? onDetach,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final action = await showMenu<VoidCallback>(
    context: context,
    position: RelativeRect.fromRect(
      position & Size.zero,
      Offset.zero & overlay.size,
    ),
    items: [
      if (onRename != null)
        PopupMenuItem(value: onRename, child: const Text('Rename…')),
      if (onMoveLeft != null)
        PopupMenuItem(value: onMoveLeft, child: const Text('Move left')),
      if (onMoveRight != null)
        PopupMenuItem(value: onMoveRight, child: const Text('Move right')),
      if (onDetach != null)
        PopupMenuItem(
          value: onDetach,
          child: const Text('Detach to new session'),
        ),
    ],
  );
  action?.call();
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

  Future<void> _showMenu(BuildContext context, Offset position) =>
      _showChatContextMenu(
        context,
        position,
        onRename: widget.onRename,
        onMoveLeft: widget.onMoveLeft,
        onMoveRight: widget.onMoveRight,
        onDetach: widget.onDetach,
      );

  @override
  Widget build(BuildContext context) {
    final chat = widget.chat;
    final hasMenu =
        widget.onRename != null ||
        widget.onMoveLeft != null ||
        widget.onMoveRight != null ||
        widget.onDetach != null;
    final chip = ChoiceChip(
      avatar: Icon(chatStatusIcon(chat), size: 16),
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

class _ChatGroupDropdown extends StatelessWidget {
  const _ChatGroupDropdown({
    required this.tooltip,
    required this.icon,
    required this.label,
    required this.chats,
    required this.selected,
    required this.itemLabel,
    required this.onSelect,
    this.onRename,
    this.onMoveLeft,
    this.onMoveRight,
    this.onDetach,
  });

  final String tooltip;
  final IconData icon;
  final String label;
  final List<ChatSummary> chats;
  final ChatSummary? selected;
  final String Function(ChatSummary) itemLabel;
  final ValueChanged<String> onSelect;
  final VoidCallback? onRename;
  final VoidCallback? onMoveLeft;
  final VoidCallback? onMoveRight;
  final VoidCallback? onDetach;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final chipTheme = theme.chipTheme;
    final isSelected = selected != null;
    final shape = chipTheme.shape is RoundedRectangleBorder
        ? chipTheme.shape! as RoundedRectangleBorder
        : RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
    final side =
        chipTheme.side ?? BorderSide(color: theme.colorScheme.outlineVariant);
    final fill = isSelected
        ? (chipTheme.selectedColor ?? theme.colorScheme.secondaryContainer)
        : (chipTheme.backgroundColor ?? Colors.transparent);
    final hasMenu =
        onRename != null ||
        onMoveLeft != null ||
        onMoveRight != null ||
        onDetach != null;

    final button = PopupMenuButton<String>(
      tooltip: tooltip,
      initialValue: selected?.resource,
      onSelected: onSelect,
      constraints: const BoxConstraints(maxHeight: 360, maxWidth: 340),
      itemBuilder: (_) => [
        for (final chat in chats)
          PopupMenuItem<String>(
            value: chat.resource,
            child: Row(
              children: [
                Icon(
                  chatStatusIcon(chat),
                  size: 16,
                  color: chat.resource == selected?.resource
                      ? theme.colorScheme.onSurface
                      : theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    itemLabel(chat),
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                  ),
                ),
                if (chat.resource == selected?.resource) ...[
                  const SizedBox(width: 8),
                  const Icon(Icons.check, size: 16),
                ],
              ],
            ),
          ),
      ],
      child: DecoratedBox(
        decoration: ShapeDecoration(
          color: fill,
          shape: shape.copyWith(side: side),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 260),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  Icons.arrow_drop_down,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (!hasMenu) return button;
    return Semantics(
      customSemanticsActions: {
        const CustomSemanticsAction(label: 'Rename'): ?onRename,
      },
      child: GestureDetector(
        onSecondaryTapUp: (details) => _showChatContextMenu(
          context,
          details.globalPosition,
          onRename: onRename,
          onMoveLeft: onMoveLeft,
          onMoveRight: onMoveRight,
          onDetach: onDetach,
        ),
        child: button,
      ),
    );
  }
}
