import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../core/ai/ai_models.dart';
import '../../l10n/app_localization.dart';
import '../product_formatters.dart';
import '../product_theme.dart';

/// Only verified passages get a time. Older chats retain their recording links.
class AiAnswerSources extends StatelessWidget {
  const AiAnswerSources({
    super.key,
    required this.run,
    required this.currentTitle,
    required this.onOpen,
    this.legacyRecords = const {},
  });

  final AiRun run;
  final String? Function(String sessionId) currentTitle;
  final Future<void> Function(String sessionId, AiCitation? citation) onOpen;
  final Map<String, String> legacyRecords;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final buttons = <Widget>[];
    for (final citation in run.citations) {
      final title = currentTitle(citation.sessionId);
      final timestamp = formatDuration(citation.startSample ~/ 16);
      final time = timestamp.startsWith('00:')
          ? timestamp.substring(3)
          : timestamp;
      final index = buttons.length;
      buttons.add(
        _SourceButton(
          key: ValueKey('ai-citation-${run.id}-$index'),
          prefix: '[${index + 1}]',
          title: title ?? citation.recordTitle,
          detail: title == null ? strings.citationRecordingMissing : time,
          onOpen: title == null
              ? null
              : () => onOpen(citation.sessionId, citation),
        ),
      );
    }
    if (run.promptVersion < aiCitationPromptVersion && run.text.isNotEmpty) {
      for (final entry in legacyRecords.entries) {
        final title = currentTitle(entry.key);
        buttons.add(
          _SourceButton(
            key: ValueKey('ai-record-${run.id}-${buttons.length}'),
            prefix: strings.citationLinkedRecord,
            title: title ?? entry.value,
            detail: title == null ? strings.citationRecordingMissing : null,
            onOpen: title == null ? null : () => onOpen(entry.key, null),
          ),
        );
      }
    }
    if (buttons.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(spacing: 6, runSpacing: 2, children: buttons),
    );
  }
}

class _SourceButton extends StatefulWidget {
  const _SourceButton({
    super.key,
    required this.prefix,
    required this.title,
    required this.detail,
    required this.onOpen,
  });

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
      child: Text(label, textAlign: TextAlign.start),
    );
  }
}
