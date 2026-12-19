import 'package:flutter/material.dart';

import '../../l10n/app_localization.dart';

class RenameConversationDialog extends StatefulWidget {
  const RenameConversationDialog({super.key, required this.initial});
  final String initial;

  @override
  State<RenameConversationDialog> createState() =>
      _RenameConversationDialogState();
}

class _RenameConversationDialogState extends State<RenameConversationDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    final title = _name.text.trim();
    if (title.isNotEmpty) Navigator.pop(context, title);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(context.strings.renameConversation),
    content: TextField(
      controller: _name,
      maxLength: 80,
      autofocus: true,
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => _save(),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.strings.cancel),
      ),
      ValueListenableBuilder<TextEditingValue>(
        valueListenable: _name,
        builder: (context, value, _) => FilledButton(
          onPressed: value.text.trim().isEmpty ? null : _save,
          child: Text(context.strings.save),
        ),
      ),
    ],
  );
}
