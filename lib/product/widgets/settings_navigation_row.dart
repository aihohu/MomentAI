import 'package:flutter/material.dart';

import '../../l10n/app_localization.dart';
import '../product_theme.dart';

AppBar settingsAppBar(
  BuildContext context,
  String title, {
  List<Widget>? actions,
}) {
  final theme = Theme.of(context);
  final style = theme.appBarTheme.titleTextStyle ?? theme.textTheme.titleLarge!;
  final available =
      MediaQuery.sizeOf(context).width -
      2 * (16 + ((actions?.length ?? 0) * 48).clamp(56, 144));
  final painter = TextPainter(
    text: TextSpan(text: title, style: style),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 2,
  )..layout(maxWidth: available.clamp(1, double.infinity));
  final height = (painter.height + 8).clamp(kToolbarHeight, double.infinity);
  final wrapManagementTitle =
      title == context.strings.svcManagement &&
      context.strings.localeName.startsWith('zh') &&
      painter.computeLineMetrics().length > 1;
  final displayTitle = wrapManagementTitle
      ? title.replaceFirst('与', '\n与')
      : title;
  painter.dispose();
  return AppBar(
    centerTitle: true,
    toolbarHeight: height,
    title: Text(
      displayTitle,
      semanticsLabel: title,
      style: style,
      maxLines: 2,
      textAlign: TextAlign.center,
    ),
    actions: actions,
  );
}

class SettingsBody extends StatelessWidget {
  const SettingsBody({super.key, required this.child, this.bottom = true});
  final Widget child;
  final bool bottom;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    bottom: bottom,
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: child,
      ),
    ),
  );
}

/// Group related settings on one surface. Rules line up with the first label,
/// including when an individual row reflows at large text sizes.
class SettingsGroup extends StatelessWidget {
  const SettingsGroup({
    super.key,
    this.title,
    required this.children,
    this.indent = ProductMetrics.gutter,
  });

  static const gap = SizedBox(height: 20);
  static const labelInset =
      ProductMetrics.gutter + ProductMetrics.icon + ProductMetrics.itemGap;

  final String? title;
  final List<Widget> children;
  final double indent;

  @override
  Widget build(BuildContext context) {
    final colors = context.productColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title case final heading?)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              ProductMetrics.itemGap,
              0,
              ProductMetrics.itemGap,
              6,
            ),
            child: SettingsSectionTitle(title: heading),
          ),
        Material(
          color: colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(ProductMetrics.groupRadius),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    indent: indent,
                    endIndent: ProductMetrics.gutter,
                  ),
                children[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class SettingsNavigationRow extends StatelessWidget {
  const SettingsNavigationRow({
    super.key,
    this.icon,
    required this.title,
    this.value,
    this.onTap,
  });
  final IconData? icon;
  final String title;
  final String? value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.productColors;
    final text = Theme.of(context).textTheme;
    return Semantics(
      button: onTap == null ? null : true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: ProductMetrics.touchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: ProductMetrics.gutter,
              vertical: ProductMetrics.rowVerticalPadding,
            ),
            child: Row(
              children: [
                if (icon case final glyph?) ...[
                  Icon(
                    glyph,
                    size: ProductMetrics.icon,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: ProductMetrics.itemGap),
                ],
                Expanded(
                  child: OverflowBar(
                    alignment: MainAxisAlignment.spaceBetween,
                    spacing: ProductMetrics.inlineGap,
                    overflowSpacing: 2,
                    children: [
                      Text(title, style: text.titleMedium),
                      if (value case final detail?)
                        Text(
                          detail,
                          style: text.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (onTap != null) ...[
                  const SizedBox(width: ProductMetrics.compactGap),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: ProductMetrics.icon,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SettingsSwitchRow extends StatelessWidget {
  const SettingsSwitchRow({
    super.key,
    required this.title,
    required this.icon,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final IconData icon;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => ListTileTheme.merge(
    minLeadingWidth: ProductMetrics.icon,
    horizontalTitleGap: ProductMetrics.itemGap,
    minTileHeight: ProductMetrics.touchTarget,
    child: SwitchListTile.adaptive(
      contentPadding: const EdgeInsetsDirectional.only(
        start: ProductMetrics.gutter,
        end: ProductMetrics.itemGap,
      ),
      secondary: Icon(
        icon,
        size: ProductMetrics.icon,
        color: context.productColors.onSurfaceVariant,
      ),
      title: Text(title),
      value: value,
      onChanged: onChanged,
    ),
  );
}

class SettingsSectionTitle extends StatelessWidget {
  const SettingsSectionTitle({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      title,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        fontWeight: FontWeight.w500,
        color: context.productColors.onSurfaceVariant,
      ),
    ),
  );
}

class SettingsSheetBody extends StatelessWidget {
  const SettingsSheetBody({
    super.key,
    required this.title,
    required this.children,
    this.showClose = false,
    this.maxHeightFactor = .78,
  });
  final String title;
  final List<Widget> children;
  final bool showClose;
  final double maxHeightFactor;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * maxHeightFactor,
      ),
      child: ListTileTheme.merge(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: ProductMetrics.compactGap,
        ),
        minTileHeight: ProductMetrics.rowHeight,
        minLeadingWidth: ProductMetrics.icon,
        horizontalTitleGap: ProductMetrics.itemGap,
        selectedColor: context.productColors.primary,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          children: [
            Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: ProductMetrics.compactGap,
                    ),
                    child: Semantics(
                      header: true,
                      child: Text(title, style: context.productSectionTitle),
                    ),
                  ),
                ),
                if (showClose) const CloseButton(),
              ],
            ),
            const SizedBox(height: ProductMetrics.inlineGap),
            ...children,
          ],
        ),
      ),
    ),
  );
}

/// A single-select preference is applied as soon as its sheet returns a value.
Future<T?> showPreferencePicker<T extends Object>(
  BuildContext context, {
  required String title,
  required String keyPrefix,
  required List<T> options,
  required T selected,
  required String Function(T) label,
  String? hint,
  bool showClose = false,
}) => showModalBottomSheet<T>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (sheet) => SettingsSheetBody(
    title: title,
    showClose: showClose,
    // Let long option lists use the safe area before they need to scroll.
    maxHeightFactor: 1,
    children: [
      if (hint != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          child: Text(
            hint,
            style: Theme.of(sheet).textTheme.bodySmall?.copyWith(
              color: sheet.productColors.onSurfaceVariant,
            ),
          ),
        ),
      for (final option in options)
        ListTile(
          key: ValueKey('$keyPrefix-${option is Enum ? option.name : option}'),
          selected: selected == option,
          title: Text(label(option)),
          trailing: selected == option ? const Icon(Icons.check_rounded) : null,
          onTap: () => Navigator.pop(sheet, option),
        ),
    ],
  ),
);

/// Keep field and helper spacing consistent across the text and speech forms.
class SettingsFormBody extends StatelessWidget {
  const SettingsFormBody({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Keep the floating label inside the field when the keyboard scrolls it
    // right up to the navigation bar.
    const field = UnderlineInputBorder(
      borderSide: BorderSide.none,
      borderRadius: BorderRadius.all(
        Radius.circular(ProductMetrics.controlRadius),
      ),
    );
    return SettingsBody(
      bottom: false,
      child: Theme(
        data: theme.copyWith(
          inputDecorationTheme: theme.inputDecorationTheme.copyWith(
            isDense: true,
            border: field,
            enabledBorder: field,
            focusedBorder: field.copyWith(
              borderSide: BorderSide(
                color: theme.colorScheme.primary,
                width: 1.5,
              ),
            ),
            errorBorder: field.copyWith(
              borderSide: BorderSide(color: theme.colorScheme.error),
            ),
            focusedErrorBorder: field.copyWith(
              borderSide: BorderSide(
                color: theme.colorScheme.error,
                width: 1.5,
              ),
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: ProductMetrics.gutter,
              vertical: ProductMetrics.inlineGap,
            ),
            helperMaxLines: 4,
            errorMaxLines: 4,
          ),
        ),
        child: child,
      ),
    );
  }
}

/// Both connection editors keep the primary action above the keyboard.
class SettingsFormFooter extends StatelessWidget {
  const SettingsFormFooter({super.key, required this.action, this.message});

  final Widget action;
  final Widget? message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 608),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (message case final feedback?) ...[
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight:
                        (MediaQuery.sizeOf(context).height -
                            MediaQuery.viewInsetsOf(context).bottom) *
                        .22,
                  ),
                  child: SingleChildScrollView(child: feedback),
                ),
                const SizedBox(height: ProductMetrics.inlineGap),
              ],
              action,
            ],
          ),
        ),
      ),
    ),
  );
}
