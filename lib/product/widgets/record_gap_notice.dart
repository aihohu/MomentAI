import 'package:flutter/material.dart';

import '../product_theme.dart';

class RecordGapNotice extends StatelessWidget {
  const RecordGapNotice(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(
        Icons.warning_amber_outlined,
        size: ProductMetrics.icon,
        color: context.productColors.tertiary,
      ),
      const SizedBox(width: ProductMetrics.inlineGap),
      Expanded(
        child: Text(
          message,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: context.productColors.tertiary,
          ),
        ),
      ),
    ],
  );
}
