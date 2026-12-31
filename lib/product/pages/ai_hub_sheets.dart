part of 'ai_hub_page.dart';

class _Composer extends StatelessWidget {
  const _Composer({
    required this.modelMenuKey,
    required this.input,
    required this.compact,
    required this.active,
    required this.conversation,
    required this.onVoiceError,
    required this.model,
    required this.options,
    required this.selected,
    required this.records,
    required this.onRemove,
    required this.enabled,
    required this.sending,
    required this.canStop,
    required this.onEdit,
    required this.onSend,
    required this.onStop,
    required this.onPickScope,
    required this.onConfigure,
    required this.onPickModel,
  });
  final GlobalKey<PopupMenuButtonState<Object>> modelMenuKey;
  final TextEditingController input;
  final bool compact, enabled, sending, canStop, active;
  final String? conversation;
  final ValueChanged<String> onVoiceError;
  final AiChatModelOption? model;
  final List<AiChatModelOption> options;
  final (String?, String?) selected;
  final Map<String, String> records;
  final ValueChanged<String> onRemove;
  final ValueChanged<String> onEdit;
  final VoidCallback onSend, onStop, onPickScope, onConfigure;
  final ValueChanged<AiChatModelOption?> onPickModel;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final field = _ChatMessageField(
      input: input,
      compact: compact,
      readOnly: sending,
      active: active && enabled,
      conversation: conversation,
      onEdit: onEdit,
      onError: onVoiceError,
    );
    final animate =
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, compact ? 4 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                flex: records.isEmpty ? 1 : 2,
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: KeyedSubtree(
                    key: const Key('ai-hub-model'),
                    child: options.isEmpty
                        ? TextButton.icon(
                            onPressed: enabled ? onConfigure : null,
                            icon: const Icon(
                              Icons.tune_rounded,
                              size: ProductMetrics.iconSmall,
                            ),
                            label: Text(strings.aiHubPickModel),
                          )
                        : PopupMenuButton<Object>(
                            key: modelMenuKey,
                            tooltip: strings.switchModel,
                            enabled: enabled,
                            onSelected: (value) {
                              if (value == 'configure') {
                                onConfigure();
                              } else {
                                onPickModel(
                                  value is AiChatModelOption ? value : null,
                                );
                              }
                            },
                            itemBuilder: (_) => [
                              CheckedPopupMenuItem(
                                value: 'default',
                                checked: selected == (null, null),
                                child: Text(strings.aiHubFollowDefault),
                              ),
                              for (final option in options)
                                CheckedPopupMenuItem(
                                  value: option,
                                  checked:
                                      selected ==
                                      (option.serviceId, option.model.id),
                                  child: Text(
                                    '${option.serviceName} · ${option.model.name}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              const PopupMenuDivider(),
                              PopupMenuItem(
                                value: 'configure',
                                child: Text(strings.aiHubConfigure),
                              ),
                            ],
                            child: Container(
                              constraints: const BoxConstraints(minHeight: 48),
                              child: Align(
                                widthFactor: 1,
                                alignment: AlignmentDirectional.centerStart,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: context
                                        .productColors
                                        .surfaceContainerLow,
                                    borderRadius: BorderRadius.circular(
                                      ProductMetrics.controlRadius,
                                    ),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Flexible(
                                          child: Text(
                                            model?.model.name ??
                                                strings.aiHubPickModel,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(
                                              context,
                                            ).textTheme.labelLarge,
                                          ),
                                        ),
                                        Icon(
                                          Icons.expand_more,
                                          size: 17,
                                          color:
                                              context.productColors.onSurface,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                  ),
                ),
              ),
              if (records.length > 1)
                Expanded(
                  flex: 3,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      key: const Key('ai-hub-linked-count'),
                      onPressed: enabled ? onPickScope : null,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                      ),
                      child: Text(strings.aiHubLinkedCount(records.length)),
                    ),
                  ),
                )
              else if (records.isNotEmpty)
                Expanded(
                  flex: 3,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final record in records.entries)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              start: ProductMetrics.inlineGap,
                            ),
                            child: InputChip(
                              key: ValueKey('ai-attached-${record.key}'),
                              avatar: const Icon(
                                Icons.subject_rounded,
                                size: ProductMetrics.iconSmall,
                              ),
                              label: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth:
                                      MediaQuery.sizeOf(context).width * .32,
                                ),
                                child: Text(
                                  record.value,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              onPressed: enabled ? onPickScope : null,
                              onDeleted: enabled
                                  ? () => onRemove(record.key)
                                  : null,
                              deleteButtonTooltipMessage:
                                  '${MaterialLocalizations.of(context).deleteButtonTooltip} · ${record.value}',
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          Container(
            decoration: BoxDecoration(
              color: context.productColors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(ProductMetrics.controlRadius),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  key: const Key('ai-hub-attach'),
                  tooltip: strings.aiHubAttach,
                  onPressed: enabled ? onPickScope : null,
                  icon: const Icon(Icons.add_rounded),
                ),
                Expanded(
                  child: animate
                      ? AnimatedSize(
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOutCubic,
                          alignment: AlignmentDirectional.bottomStart,
                          child: field,
                        )
                      : field,
                ),
                IconButton.filled(
                  key: const Key('ai-hub-send'),
                  tooltip: canStop
                      ? strings.stopGenerating
                      : strings.sendQuestion,
                  onPressed: canStop
                      ? onStop
                      : enabled && model != null && input.text.trim().isNotEmpty
                      ? onSend
                      : null,
                  icon: Icon(
                    canStop ? Icons.stop_rounded : Icons.arrow_upward_rounded,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ScopePicker extends StatefulWidget {
  const _ScopePicker({
    required this.records,
    required this.selected,
    required this.loadSource,
  });
  final Future<AiSourceSnapshot> Function(String) loadSource;
  final List<SessionSummary> records;
  final Map<String, String> selected;
  @override
  State<_ScopePicker> createState() => _ScopePickerState();
}

class _ScopePickerState extends State<_ScopePicker> {
  // Read only visible records whose live counters might not reflect post-ASR.
  final _warnings = <String, Future<String?>>{};
  Future<String?> _warning(SessionSummary session) async {
    try {
      final source = await widget.loadSource(session.sessionId);
      if (source.text.trim().isEmpty) return l10n.scopeTextAbsent;
      if (session.hasTranscriptionGaps &&
          source.hasGaps &&
          !session.showAudioGapWarning) {
        return l10n.scopeTextPartial;
      }
    } on Object {
      // Failure to read is not evidence of missing words.
    }
    return null;
  }

  Widget _subtitle(SessionSummary r) {
    final details =
        '${sessionSourceLabel(r)} · ${formatSessionDate(r.startedAt)} · ${formatDuration(r.durationMs)}';
    if (r.transcriptCount > 0 && !r.hasTranscriptionGaps) return Text(details);
    return FutureBuilder<String?>(
      key: ValueKey(r.sessionId),
      future: _warnings.putIfAbsent(r.sessionId, () => _warning(r)),
      builder: (_, result) => Text([details, ?result.data].join(' · ')),
    );
  }

  late final Map<String, String> _selected = {
    for (final record in widget.records)
      if (widget.selected.containsKey(record.sessionId))
        record.sessionId: _recordName(record),
  };
  final _search = TextEditingController();
  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.strings, q = _search.text.trim().toLowerCase();
    final records = widget.records
        .where((r) => _recordName(r).toLowerCase().contains(q))
        .toList();
    return Scaffold(
      appBar: AppBar(title: Text(strings.aiHubChooseScope)),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: TextField(
                key: const Key('ai-hub-scope-search'),
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: strings.searchLocalRecordings,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: q.isEmpty
                      ? null
                      : IconButton(
                          tooltip: strings.clearSearch,
                          onPressed: () => setState(_search.clear),
                          icon: const Icon(Icons.close),
                        ),
                ),
              ),
            ),
            Expanded(
              child: records.isEmpty
                  ? Center(
                      child: Text(
                        q.isEmpty
                            ? strings.aiHubNoRecordings
                            : strings.noMatchingContentTryAnotherKeyword,
                      ),
                    )
                  : ListView.separated(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: records.length,
                      separatorBuilder: (_, _) =>
                          const Divider(height: 1, indent: 56),
                      itemBuilder: (context, i) {
                        final r = records[i];
                        return CheckboxListTile(
                          key: ValueKey('ai-scope-${r.sessionId}'),
                          value: _selected.containsKey(r.sessionId),
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(_recordName(r)),
                          subtitle: _subtitle(r),
                          onChanged: (checked) => setState(() {
                            if (checked == true) {
                              _selected[r.sessionId] = _recordName(r);
                            } else {
                              _selected.remove(r.sessionId);
                            }
                          }),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                children: [
                  if (_selected.isNotEmpty)
                    TextButton(
                      onPressed: () => setState(_selected.clear),
                      child: Text(strings.aiHubClearScope),
                    ),
                  FilledButton(
                    key: const Key('ai-scope-apply'),
                    onPressed: () => Navigator.pop(context, _selected),
                    child: Text(
                      _selected.isEmpty
                          ? strings.aiHubOrdinary
                          : '${strings.aiHubApply} (${_selected.length})',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChatHistory extends StatefulWidget {
  const _ChatHistory({
    required this.chats,
    required this.runs,
    required this.current,
    required this.onPick,
    required this.onNew,
    required this.onRename,
    required this.onDelete,
    required this.onShare,
  });
  final List<AiConversation> chats;
  final List<AiRun> runs;
  final String? current;
  final ValueChanged<AiConversation> onPick, onRename, onDelete;
  final ValueChanged<AiConversation>? onShare;
  final VoidCallback onNew;
  @override
  State<_ChatHistory> createState() => _ChatHistoryState();
}

class _ChatHistoryState extends State<_ChatHistory> {
  String _query = '';
  @override
  Widget build(BuildContext context) {
    final strings = context.strings, q = _query.trim().toLowerCase();
    final chats = widget.chats.where((c) {
      final matches = [
        c.title,
        c.draft,
        ...c.records.values,
        ...widget.runs
            .where((r) => r.conversationId == c.id)
            .map((r) => r.question),
      ];
      return matches.any((v) => v.toLowerCase().contains(q));
    }).toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return Drawer(
      width: (MediaQuery.sizeOf(context).width - 40)
          .clamp(180.0, 330.0)
          .toDouble(),
      child: SafeArea(
        child: Column(
          children: [
            ListTile(
              title: Text(
                strings.chatHistory,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              trailing: IconButton(
                tooltip: strings.close,
                onPressed: () => Scaffold.of(context).closeDrawer(),
                icon: const Icon(Icons.close),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.note_add_outlined),
              title: Text(strings.newConversation),
              onTap: widget.onNew,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: strings.searchQuestionsOrRecordings,
                  prefixIcon: const Icon(Icons.search),
                ),
              ),
            ),
            Expanded(
              child: chats.isEmpty
                  ? Center(
                      child: Text(
                        q.isEmpty
                            ? strings.aiHubNoHistory
                            : strings.noMatchingContentTryAnotherKeyword,
                      ),
                    )
                  : ListView.builder(
                      itemCount: chats.length,
                      itemBuilder: (ctx, i) {
                        final c = chats[i],
                            hasMessages = widget.runs.any(
                              (r) => r.conversationId == c.id,
                            );
                        final title =
                            !hasMessages &&
                                c.draft.trim().isNotEmpty &&
                                (c.title == strings.newConversation ||
                                    c.title.isEmpty)
                            ? c.draft
                            : c.title;
                        return ListTile(
                          key: ValueKey('ai-history-${c.id}'),
                          selected: c.id == widget.current,
                          title: Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            [
                              if (c.draft.isNotEmpty) strings.aiHubDraft,
                              c.records.isEmpty
                                  ? strings.aiHubOrdinary
                                  : c.records.values.join(' · '),
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => widget.onPick(c),
                          trailing: PopupMenuButton<String>(
                            onSelected: (v) {
                              if (v == 'rename') widget.onRename(c);
                              if (v == 'delete') widget.onDelete(c);
                              if (v == 'share') widget.onShare?.call(c);
                            },
                            itemBuilder: (_) => [
                              PopupMenuItem(
                                value: 'rename',
                                child: Text(strings.renameConversation),
                              ),
                              if (hasMessages && widget.onShare != null)
                                PopupMenuItem(
                                  value: 'share',
                                  child: Text(strings.aiHubExport),
                                ),
                              PopupMenuItem(
                                value: 'delete',
                                child: Text(strings.deleteConversation),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FailureLine extends StatelessWidget {
  const _FailureLine({required this.message, required this.onRetry});
  final String message;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    child: Row(
      children: [
        Expanded(
          child: Text(
            message,
            style: TextStyle(color: context.productColors.error),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (onRetry != null)
          TextButton(onPressed: onRetry, child: Text(context.strings.retry)),
      ],
    ),
  );
}
