import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:momentai/l10n/app_localization.dart';

import '../home_preferences.dart';
import '../product_theme.dart';

/// Positioned in the Home content area, between its toolbar and navigation bar.
class HomeRecorderButton extends StatefulWidget {
  const HomeRecorderButton({
    super.key,
    required this.preferences,
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final HomePreferences preferences;
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  State<HomeRecorderButton> createState() => _HomeRecorderButtonState();
}

class _HomeRecorderButtonState extends State<HomeRecorderButton> {
  Offset? _drag;
  bool? _landedLeft;
  double? _landedY;
  int _move = 0;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        const diameter = 56.0;
        const inset = 12.0;
        final dx = math.max(0.0, box.maxWidth - diameter - 2 * inset);
        final dy = math.max(0.0, box.maxHeight - diameter - 2 * inset);
        if (box.maxHeight < diameter + 2 * inset ||
            box.maxWidth < diameter + 2 * inset) {
          return const SizedBox.shrink();
        }
        final left = _landedLeft ?? widget.preferences.recorderOnLeft;
        final y = _landedY ?? widget.preferences.recorderY;
        final at = _drag ?? Offset(left ? 0 : dx, dy * y);
        return Stack(
          children: [
            Positioned(
              left: inset + at.dx.clamp(0, dx),
              top: inset + at.dy.clamp(0, dy),
              child: GestureDetector(
                onPanStart: (_) => setState(() => _drag = at),
                onPanUpdate: (event) {
                  final next = (_drag ?? at) + event.delta;
                  setState(
                    () => _drag = Offset(
                      next.dx.clamp(0, dx).toDouble(),
                      next.dy.clamp(0, dy).toDouble(),
                    ),
                  );
                },
                onPanCancel: () => setState(() => _drag = null),
                onPanEnd: (_) async {
                  final end = _drag ?? at;
                  final left = end.dx <= dx / 2;
                  final fraction = dy == 0 ? y : end.dy / dy;
                  final move = ++_move;
                  setState(() {
                    _drag = null;
                    _landedLeft = left;
                    _landedY = fraction;
                  });
                  try {
                    await widget.preferences.moveRecorder(
                      left: left,
                      y: fraction,
                    );
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            context.strings.homeSavePreferenceError,
                          ),
                        ),
                      );
                    }
                  } finally {
                    if (mounted && move == _move) {
                      setState(() {
                        _landedLeft = null;
                        _landedY = null;
                      });
                    }
                  }
                },
                child: FloatingActionButton(
                  key: const Key('product-primary-action'),
                  heroTag: 'product-home-record',
                  tooltip: widget.label,
                  shape: const CircleBorder(),
                  backgroundColor: context.productColors.primary,
                  foregroundColor: context.productColors.onPrimary,
                  onPressed: widget.onPressed,
                  child: Icon(widget.icon),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
