import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../../domain/speaker/speaker_diarization.dart';
import '../product_formatters.dart';
import '../product_theme.dart';
import '../speaker_localization.dart';

class SpeakerEditorSheet extends StatefulWidget {
  const SpeakerEditorSheet({
    super.key,
    required this.document,
    required this.speakerId,
    required this.onSave,
    this.chooseSpeaker = false,
    this.onPreview,
    this.onStopPreview,
  });

  final SpeakerDiarizationDocument document;
  final String speakerId;
  final bool chooseSpeaker;
  final Future<void> Function(SpeakerDiarizationSegment)? onPreview;
  final VoidCallback? onStopPreview;
  final Future<String?> Function(SpeakerEdit edit) onSave;

  @override
  State<SpeakerEditorSheet> createState() => _SpeakerEditorSheetState();
}

class _SpeakerEditorSheetState extends State<SpeakerEditorSheet> {
  late String _speakerId = widget.speakerId;
  final _drafts = <String, String>{};
  late var _preview = _previewFor(_speakerId);

  ({SpeakerDiarizationSegment clip, bool overlapping})? _previewFor(
    String id,
  ) => widget.onPreview == null
      ? null
      : speakerPreviewRange(widget.document, id);

  void _selectSpeaker(String? id) {
    if (id == null || id == _speakerId) return;
    widget.onStopPreview?.call();
    setState(() {
      _drafts[_speakerId] = _name.text;
      _speakerId = id;
      _name.text = _drafts[id] ?? widget.document.labels.names[id] ?? '';
      _targetId = null;
      _error = null;
      _preview = _previewFor(id);
    });
  }

  late final _name = TextEditingController(
    text: widget.document.labels.names[_speakerId] ?? '',
  );
  String? _targetId;
  String? _error;
  bool _saving = false;
  bool get _nameChanged =>
      _name.text.trim() != (widget.document.labels.names[_speakerId] ?? '');
  bool _previewing = false;

  Future<void> _togglePreview() async {
    if (_previewing) {
      widget.onStopPreview?.call();
      return;
    }
    setState(() {
      _previewing = true;
      _error = null;
    });
    try {
      await widget.onPreview?.call(_preview!.clip);
    } catch (_) {
      if (mounted) _error = l10n.couldNotPlayThisPositionTryAgain;
    } finally {
      if (mounted) setState(() => _previewing = false);
    }
  }

  @override
  void dispose() {
    widget.onStopPreview?.call();
    _name.dispose();
    super.dispose();
  }

  Future<void> _save(SpeakerEdit edit) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.onSave(edit);
    } catch (_) {
      error = l10n.changesWereNotSavedTryAgainShortly;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = error;
    });
    if (error == null) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    context.strings; // Rebuild when the application language changes.
    final document = widget.document;
    final others = document.speakerIds.where((id) => id != _speakerId);
    return PopScope(
      canPop: !_saving,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.manageSpeakers,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.close,
                    onPressed: _saving ? null : () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                l10n.namesApplyOnlyToThisRecordingClear,
                style: TextStyle(color: context.productColors.onSurfaceVariant),
              ),
              if (widget.chooseSpeaker && document.speakerIds.length > 1) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: const Key('review-speaker-selector'),
                  initialValue: _speakerId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l10n.speaker,
                    border: const OutlineInputBorder(),
                  ),
                  items: [
                    for (final id in document.speakerIds)
                      DropdownMenuItem(
                        value: id,
                        child: Text(
                          localizedSpeakerName(document, id),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _saving ? null : _selectSpeaker,
                ),
              ],
              if (_preview case final preview?)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const Key('speaker-preview'),
                    onPressed: _saving ? null : _togglePreview,
                    icon: Icon(
                      _previewing
                          ? Icons.stop_rounded
                          : Icons.play_arrow_rounded,
                    ),
                    label: Text(
                      _previewing
                          ? l10n.stopPlayback
                          : '${preview.overlapping ? l10n.speakerReviewOverlapAudio : l10n.audioAudition} · ${formatDuration(preview.clip.startSample ~/ 16)}',
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('speaker-name-input'),
                controller: _name,
                enabled: !_saving,
                maxLength: 40,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: l10n.speakerName,
                  hintText: localizedSpeakerDefault(_speakerId),
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) {
                  if (_nameChanged) {
                    _save(SpeakerEdit.rename(_speakerId, _name.text));
                  }
                },
              ),
              FilledButton(
                key: const Key('save-speaker-name'),
                onPressed: _saving || !_nameChanged
                    ? null
                    : () => _save(SpeakerEdit.rename(_speakerId, _name.text)),
                child: Text(l10n.saveName),
              ),
              if (others.isNotEmpty) ...[
                const SizedBox(height: 16),
                KeyedSubtree(
                  key: ValueKey(_speakerId),
                  child: ExpansionTile(
                    key: const Key('expand-speaker-merge'),
                    tilePadding: EdgeInsets.zero,
                    expandedAlignment: AlignmentDirectional.centerStart,
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    title: Text(l10n.mergeDuplicateSpeakers),
                    children: [
                      const SizedBox(height: 8),
                      Text(
                        l10n.ifIsTheSamePersonAsAnother(
                          (localizedSpeakerName(
                            document,
                            _speakerId,
                          )).toString(),
                        ),
                        style: TextStyle(
                          color: context.productColors.onSurfaceVariant,
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        key: const Key('speaker-merge-target'),
                        initialValue: _targetId,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: l10n.mergeInto,
                          border: OutlineInputBorder(),
                        ),
                        items: [
                          for (final id in others)
                            DropdownMenuItem(
                              value: id,
                              enabled: document.canMergeSpeakers(
                                _speakerId,
                                id,
                              ),
                              child: Text(
                                document.canMergeSpeakers(_speakerId, id)
                                    ? localizedSpeakerName(document, id)
                                    : l10n.overlapDetected(
                                        (localizedSpeakerName(
                                          document,
                                          id,
                                        )).toString(),
                                      ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: _saving
                            ? null
                            : (id) => setState(() => _targetId = id),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        l10n.speakersWithOverlappingSpeechCannotBeMerged,
                        style: TextStyle(
                          color: context.productColors.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton(
                        key: const Key('merge-speakers'),
                        onPressed: _saving || _targetId == null
                            ? null
                            : () => _save(
                                SpeakerEdit.merge(_speakerId, _targetId!),
                              ),
                        child: Text(l10n.mergeIntoSelectedSpeaker),
                      ),
                    ],
                  ),
                ),
              ],
              if (_saving) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  key: const Key('speaker-editor-error'),
                  style: TextStyle(color: context.productColors.error),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
