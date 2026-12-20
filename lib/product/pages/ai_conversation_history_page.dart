import 'package:flutter/material.dart';

import '../../core/ai/ai_models.dart';
import '../../core/ai/ai_session_engine.dart';
import '../../l10n/app_localization.dart';
import '../ai_chat_presentation.dart';
import '../ai_formatters.dart';
import '../product_theme.dart';
import '../widgets/dialog_destructive_action.dart';
import '../widgets/rename_conversation_dialog.dart';

class AiConversationHistoryPage extends StatefulWidget {
  const AiConversationHistoryPage({
    super.key,
    required this.engine,
    required this.selectedId,
    this._recordTitle,
  });
  final AiSessionEngine engine;
  final String? selectedId;
  final String? _recordTitle;
  String get recordTitle => _recordTitle ?? l10n.currentRecording;
  @override
  State<AiConversationHistoryPage> createState() =>
      _AiConversationHistoryPageState();
}

class _AiConversationHistoryPageState extends State<AiConversationHistoryPage> {
  String? _error;
  final _search = TextEditingController();
  var _query = '';

  Future<void> _createConversation() async {
    try {
      final id = await widget.engine.createConversation();
      if (mounted) Navigator.pop(context, id);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is AiFailure
              ? error.message
              : l10n.couldNotCreateAConversation,
        );
      }
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _rename(AiConversation conversation) async {
    final title = await showDialog<String>(
      context: context,
      builder: (_) => RenameConversationDialog(initial: conversation.title),
    );
    if (title == null || !mounted) return;
    try {
      await widget.engine.renameConversation(conversation.id, title);
      if (mounted) setState(() => _error = null);
    } catch (error) {
      if (mounted) {
        setState(
          () =>
              _error = error is AiFailure ? error.message : l10n.couldNotRename,
        );
      }
    }
  }

  Future<void> _delete(AiConversation conversation) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(l10n.delete(conversation.title)),
        content: Text(l10n.thisDeletesQuestionsAndAnswersInThis),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          DialogDestructiveAction(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.delete353),
          ),
        ],
      ),
    );
    if (approved == true && mounted) {
      await widget.engine.deleteConversation(conversation.id);
      setState(() {});
    }
  }

  Future<void> _showActions(AiConversation conversation) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: Text(l10n.renameConversation),
                onTap: () => Navigator.pop(context, 'rename'),
              ),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: context.productColors.error,
                ),
                title: Text(
                  l10n.deleteConversation,
                  style: TextStyle(color: context.productColors.error),
                ),
                onTap: () => Navigator.pop(context, 'delete'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'rename') {
      await _rename(conversation);
    } else if (action == 'delete') {
      await _delete(conversation);
    }
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final conversations = widget.engine.document.recentConversations;
    final normalized = _query.trim().toLowerCase();
    final filtered = normalized.isEmpty
        ? conversations
        : conversations
              .where(
                (conversation) =>
                    conversation.title.toLowerCase().contains(normalized),
              )
              .toList(growable: false);
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text(l10n.chatHistory),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1),
        ),
        actions: [
          IconButton(
            key: const Key('ai-history-new-chat'),
            tooltip: l10n.newConversation393,
            onPressed: _createConversation,
            icon: const Icon(Icons.add_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 28),
          children: [
            TextField(
              key: const Key('ai-history-search'),
              controller: _search,
              onChanged: (value) => setState(() => _query = value),
              decoration: InputDecoration(
                hintText: l10n.searchQuestionsOrRecordings,
                prefixIcon: Icon(Icons.search_rounded, size: 20),
                isDense: true,
                filled: true,
                fillColor: context.productColors.surfaceContainerLow,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(13)),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(13)),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 22),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: context.productColors.error),
              ),
            if (filtered.isNotEmpty) ...[
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.recent,
                      style: TextStyle(
                        fontSize: 13,
                        color: context.productColors.onSurfaceVariant,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    l10n.conversations(filtered.length.toString()),
                    style: TextStyle(
                      fontSize: 12,
                      color: context.productColors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
            ],
            Material(
              color: Colors.transparent,
              child: Column(
                children: [
                  for (var index = 0; index < filtered.length; index++) ...[
                    ListTile(
                      key: Key('ai-conversation-${filtered[index].id}'),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 2),
                      leading: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: context.productColors.primaryContainer,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 19,
                          color: context.productColors.primary,
                        ),
                      ),
                      title: Text(
                        filtered[index].title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(
                        widget.recordTitle.isEmpty
                            ? l10n.untitledRecording
                            : widget.recordTitle,
                      ),
                      onTap: () => Navigator.pop(context, filtered[index].id),
                      onLongPress: () => _showActions(filtered[index]),
                      trailing: _ConversationMeta(
                        time: formatConversationTime(filtered[index].updatedAt),
                        selected: filtered[index].id == widget.selectedId,
                      ),
                    ),
                    if (index != filtered.length - 1)
                      const Divider(height: 1, indent: 72),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ConversationMeta extends StatelessWidget {
  const _ConversationMeta({required this.time, required this.selected});

  final String time;
  final bool selected;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 42,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          time,
          style: TextStyle(
            color: context.productColors.onSurfaceVariant,
            fontSize: 12,
          ),
        ),
        if (selected)
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: context.productColors.primary,
              shape: BoxShape.circle,
            ),
          ),
      ],
    ),
  );
}
