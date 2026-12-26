import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localization.dart';
import '../product_theme.dart';
import '../widgets/settings_navigation_row.dart';
import 'update_page.dart';

class HelpCenterPage extends StatefulWidget {
  const HelpCenterPage({super.key, required this.actions});
  final Map<String, (String, VoidCallback)> actions;

  @override
  State<HelpCenterPage> createState() => _HelpCenterPageState();
}

class _HelpCenterPageState extends State<HelpCenterPage> {
  final _search = TextEditingController();
  late final _guide = rootBundle
      .loadString('assets/support/guide.json')
      .then((s) => jsonDecode(s) as Map);
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final lang = Localizations.localeOf(context).languageCode == 'zh'
        ? 'zh'
        : 'en';
    return Scaffold(
      appBar: settingsAppBar(context, s.helpCenter),
      body: SettingsBody(
        child: FutureBuilder(
          future: _guide,
          builder: (context, snapshot) {
            if (snapshot.hasError) return Center(child: Text(s.helpLoadError));
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator.adaptive());
            }
            final guide = snapshot.requireData;
            final groups = guide['categories'] as Map;
            final articles = (guide['articles'] as List).cast<Map>();
            final matches = articles.where((article) {
              if (_query.isEmpty) return article['featured'] == true;
              final fields = [
                groups[article['section']][lang],
                ...article[lang] as List,
                ...?article['searchTerms'] as List?,
              ];
              return fields.join(' ').toLowerCase().contains(_query);
            });
            return ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.symmetric(
                horizontal: ProductMetrics.gutter,
                vertical: ProductMetrics.itemGap,
              ),
              children: [
                TextField(
                  key: const Key('help-search'),
                  controller: _search,
                  textInputAction: TextInputAction.search,
                  onTapOutside: (_) =>
                      FocusManager.instance.primaryFocus?.unfocus(),
                  onChanged: (value) =>
                      setState(() => _query = value.trim().toLowerCase()),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    hintText: s.helpSearch,
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: MaterialLocalizations.of(
                              context,
                            ).deleteButtonTooltip,
                            onPressed: () {
                              _search.clear();
                              setState(() => _query = '');
                            },
                            icon: const Icon(Icons.close_rounded),
                          ),
                  ),
                ),
                SettingsGroup.gap,
                if (matches.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(ProductMetrics.gutter),
                    child: Text(s.helpEmpty),
                  )
                else
                  SettingsGroup(
                    title: _query.isEmpty ? s.helpPopular : null,
                    children: [
                      for (final item in matches)
                        _question(context, item, lang),
                    ],
                  ),
                if (_query.isEmpty) ...[
                  SettingsGroup.gap,
                  SettingsGroup(
                    title: s.helpTopics,
                    indent: SettingsGroup.labelInset,
                    children: [
                      for (final section in groups.keys)
                        SettingsNavigationRow(
                          key: Key('help-topic-$section'),
                          icon: switch (section) {
                            'record' => Icons.mic_none_rounded,
                            'speech' => Icons.graphic_eq_rounded,
                            'ai' => Icons.auto_awesome_outlined,
                            _ => Icons.folder_outlined,
                          },
                          title: groups[section][lang],
                          onTap: () => Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (ctx) => Scaffold(
                                appBar: settingsAppBar(
                                  ctx,
                                  groups[section][lang],
                                ),
                                body: SettingsBody(
                                  child: ListView(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: ProductMetrics.gutter,
                                      vertical: ProductMetrics.itemGap,
                                    ),
                                    children: [
                                      SettingsGroup(
                                        children: [
                                          for (final item in articles.where(
                                            (a) => a['section'] == section,
                                          ))
                                            _question(ctx, item, lang),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  SettingsGroup.gap,
                  SettingsGroup(
                    children: [
                      SettingsNavigationRow(
                        icon: Icons.mail_outline_rounded,
                        title: s.helpFeedback,
                        onTap: () => openSupportLink(
                          context,
                          'https://moment.hohu.org/${lang == 'zh' ? '' : 'en/'}support/#contact',
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.all(ProductMetrics.gutter),
                    child: Text(
                      s.helpFeedbackHint,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: context.productColors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _question(BuildContext context, Map article, String lang) {
    final text = (article[lang] as List).cast<String>();
    final action = widget.actions[article['action']];
    return SettingsNavigationRow(
      title: text.first,
      onTap: () {
        FocusManager.instance.primaryFocus?.unfocus();
        Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (ctx) => Scaffold(
              appBar: settingsAppBar(ctx, ctx.strings.helpCenter),
              body: SettingsBody(
                child: ListView(
                  padding: const EdgeInsets.all(ProductMetrics.gutter),
                  children: [
                    Text(text.first, style: Theme.of(ctx).textTheme.titleLarge),
                    for (final paragraph in text.skip(1)) ...[
                      const SizedBox(height: ProductMetrics.gutter),
                      SelectableText(paragraph, style: ctx.productReadingBody),
                    ],
                    if (action != null) ...[
                      SettingsGroup.gap,
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          key: const Key('help-go'),
                          onPressed: action.$2,
                          iconAlignment: IconAlignment.end,
                          icon: const Icon(
                            Icons.arrow_forward_rounded,
                            size: ProductMetrics.icon,
                          ),
                          label: Text(action.$1),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
