import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/ai/ai_models.dart';
import '../../l10n/app_localization.dart';
import '../product_formatters.dart';
import '../product_theme.dart';

/// Only verified passages get a time. Older chats retain their recording links.
class AiAnswerSources extends StatefulWidget {
  const AiAnswerSources({
    super.key,
    required this.run,
    required this.currentTitle,
    required this.onOpen,
    this.legacyRecords = const {},
    this.cues = const {},
  });

  final AiRun run;
  final Map<AiCitation, AiCitation> cues;
  final String? Function(String sessionId) currentTitle;
  final Future<void> Function(String sessionId, AiCitation? citation) onOpen;
  final Map<String, String> legacyRecords;

  @override
  State<AiAnswerSources> createState() => _AiAnswerSourcesState();
}

class _AiAnswerSourcesState extends State<AiAnswerSources>
    with AutomaticKeepAliveClientMixin {
  static const _limit = 3;
  bool _expanded = false;

  @override
  bool get wantKeepAlive => _expanded;

  @override
  void didUpdateWidget(AiAnswerSources oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.run.id != oldWidget.run.id) {
      _expanded = false;
      updateKeepAlive();
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final run = widget.run;
    final strings = context.strings;
    final buttons = <Widget>[];
    final groups = <String, List<Widget>>{};
    final names = <String, String>{};
    final missing = <String>{};
    for (final (index, saved) in run.citations.indexed) {
      final citation = widget.cues[saved] ?? saved;
      final id = citation.sessionId;
      final title = widget.currentTitle(id);
      names[id] = title ?? citation.recordTitle;
      if (!_expanded && index >= _limit) {
        if (title == null) missing.add(id);
        continue;
      }
      final timestamp = formatDuration(citation.playbackSample ~/ 16);
      final time = timestamp.startsWith('00:')
          ? timestamp.substring(3)
          : timestamp;
      groups
          .putIfAbsent(id, () => [])
          .add(
            _SourceButton(
              key: ValueKey('ai-citation-${run.id}-$index'),
              prefix: '[${index + 1}]',
              title: names[id]!,
              compact: run.citations.length > 1,
              detail: title == null ? strings.citationRecordingMissing : time,
              onOpen: title == null ? null : () => widget.onOpen(id, citation),
            ),
          );
    }
    for (final entry in groups.entries) {
      final name = names[entry.key]!;
      final sameName = names.keys.where((id) => names[id] == name).toList();
      buttons.add(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (run.citations.length > 1)
              Text(
                sameName.length > 1
                    ? '$name · ${sameName.indexOf(entry.key) + 1}'
                    : name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            Wrap(spacing: 6, runSpacing: 2, children: entry.value),
          ],
        ),
      );
    }
    if (run.citations.length > _limit) {
      if (missing.isNotEmpty) {
        buttons.add(Text(strings.citationRecordingMissing));
      }
      buttons.add(
        TextButton(
          onPressed: () {
            setState(() => _expanded = !_expanded);
            updateKeepAlive();
          },
          child: Text(
            _expanded
                ? strings.fewerSources
                : '${strings.moreSources} (${run.citations.length})',
          ),
        ),
      );
    }
    if (run.promptVersion < aiCitationPromptVersion && run.text.isNotEmpty) {
      for (final entry in widget.legacyRecords.entries) {
        final title = widget.currentTitle(entry.key);
        buttons.add(
          _SourceButton(
            key: ValueKey('ai-record-${run.id}-${buttons.length}'),
            prefix: strings.citationLinkedRecord,
            title: title ?? entry.value,
            detail: title == null ? strings.citationRecordingMissing : null,
            onOpen: title == null ? null : () => widget.onOpen(entry.key, null),
          ),
        );
      }
    }
    if (buttons.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: buttons,
      ),
    );
  }
}

class _SourceButton extends StatefulWidget {
  const _SourceButton({
    super.key,
    this.compact = false,
    required this.prefix,
    required this.title,
    required this.detail,
    required this.onOpen,
  });

  final bool compact;
  final String prefix, title;
  final String? detail;
  final Future<void> Function()? onOpen;

  @override
  State<_SourceButton> createState() => _SourceButtonState();
}

class _SourceButtonState extends State<_SourceButton> {
  final _focus = FocusNode();

  double? _offsetInList() {
    final object = context.findRenderObject();
    if (object == null || !object.attached) return null;
    return RenderAbstractViewport.maybeOf(
      object,
    )?.getOffsetToReveal(object, 0).offset;
  }

  Future<void> _open() async {
    final position = Scrollable.maybeOf(context)?.position;
    final offset = position?.pixels;
    final anchor = _offsetInList();
    _focus.requestFocus();
    await widget.onOpen!();
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    _focus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final current = Scrollable.maybeOf(context)?.position;
      if (current == null ||
          current != position ||
          !current.hasContentDimensions ||
          offset == null) {
        return;
      }
      // Answer notices can reflow earlier rows while the source is open.
      // Keep the tapped citation at its original place in the viewport.
      final after = _offsetInList();
      final shift = anchor == null || after == null ? 0 : after - anchor;
      final target = (offset + shift).clamp(
        current.minScrollExtent,
        current.maxScrollExtent,
      );
      if ((current.pixels - target).abs() > 0.5) current.jumpTo(target);
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = [
      '${widget.prefix} ${widget.title}',
      ?widget.detail,
    ].join(' · ');
    return TextButton(
      focusNode: _focus,
      onPressed: widget.onOpen == null ? null : _open,
      style: TextButton.styleFrom(
        foregroundColor: context.productColors.primary,
        backgroundColor: context.productColors.primaryContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        minimumSize: const Size(48, 36),
        tapTargetSize: MaterialTapTargetSize.padded,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: AlignmentDirectional.centerStart,
      ),
      child: Text(
        widget.compact ? '${widget.prefix} ${widget.detail}' : label,
        semanticsLabel: label,
        textAlign: TextAlign.start,
      ),
    );
  }
}
