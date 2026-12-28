import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/util/i18n.dart';
import 'package:localsend_app/util/native/context_menu_helper.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:localsend_app/widget/tv_focus_ring.dart';
import 'package:refena_flutter/refena_flutter.dart';

class LanguagePage extends StatelessWidget {
  const LanguagePage({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Translations.of(context);
    final activeLocale = context.ref.watch(settingsProvider.select((s) => s.locale));
    final isTv = context.ref.watch(tvProvider);
    const shape = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(10)));
    return Scaffold(
      appBar: AppBar(
        title: Text(t.settingsTab.general.language),
      ),
      body: ResponsiveListView(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 20),
        children: [
          ...[
            null,
            ...AppLocale.values,
          ].map((locale) {
            return TvFocusRing.around(
              shape: shape,
              child: ListTile(
                shape: shape,
                // On TV, start on the first item instead of the AppBar's back button.
                // Not on the active language: the list is lazy, so an item further down may not be built or be off-screen.
                autofocus: isTv && locale == null,
                onTap: () async {
                  await context.ref.notifier(settingsProvider).setLocale(locale);
                  if (locale == null) {
                    await LocaleSettings.useDeviceLocale();
                  } else {
                    await LocaleSettings.setLocale(locale);
                  }
                  updateContextMenuLanguage();
                },
                title: Row(
                  children: [
                    Flexible(
                      child: Text(locale?.getLocaleName() ?? t.settingsTab.general.languageOptions.system),
                    ),
                    if (locale == activeLocale) ...[
                      const SizedBox(width: 10),
                      const Icon(Icons.check_circle, color: Colors.green),
                    ],
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }
}
