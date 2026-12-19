import 'package:flutter/material.dart';

import '../product/widgets/settings_navigation_row.dart';
import 'app_localization.dart';
import 'language_controller.dart';

class LanguagePicker extends StatelessWidget {
  const LanguagePicker({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = LanguageScope.maybeOf(context);
    if (controller == null) return const SizedBox.shrink();
    final strings = context.strings;
    String label(AppLanguage value) => switch (value) {
      AppLanguage.system => strings.languageSystem,
      AppLanguage.zh => strings.languageChinese,
      AppLanguage.en => strings.languageEnglish,
    };
    return SettingsNavigationRow(
      key: const Key('app-language'),
      icon: Icons.language,
      title: strings.appLanguage,
      value: label(controller.selection),
      onTap: controller.saving
          ? null
          : () async {
              final selected = await showPreferencePicker(
                context,
                title: strings.appLanguage,
                keyPrefix: 'language',
                options: AppLanguage.values,
                selected: controller.selection,
                label: label,
              );
              if (selected == null || !context.mounted) return;
              try {
                await controller.select(selected);
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(context.strings.languageSaveFailed)),
                  );
                }
              }
            },
    );
  }
}
