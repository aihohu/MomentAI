import 'package:flutter/material.dart';

/// Confirms deletion or discards edits. Keeps the reversible choice neutral.
class DialogDestructiveAction extends StatelessWidget {
  const DialogDestructiveAction({
    super.key,
    required this.onPressed,
    required this.child,
  });

  final VoidCallback onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      foregroundColor: Theme.of(context).colorScheme.error,
    ),
    onPressed: onPressed,
    child: child,
  );
}
