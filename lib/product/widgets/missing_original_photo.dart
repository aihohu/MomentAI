import 'package:flutter/material.dart';

import '../../l10n/app_localization.dart';

class MissingOriginalPhoto extends StatelessWidget {
  const MissingOriginalPhoto({super.key, this.color});

  final Color? color;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Text(
        context.strings.originalPhotoUnavailable,
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: color),
      ),
    ),
  );
}
