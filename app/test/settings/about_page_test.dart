import 'dart:ui' show SemanticsAction;

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/settings/about_page.dart';
import 'package:dsh_app/ui/settings/settings_widgets.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_fonts.dart';

const _profiles = [
  ('about-author-website', 'https://chimneys.ai'),
  ('about-author-bilibili', 'https://b23.tv/9WBns6Y'),
  ('about-author-x', 'https://x.com/cccch1mneyyyy'),
  ('about-author-github', 'https://github.com/ccch1mneyyy'),
];

const _projectLinks = [
  ('about-lite-repo', 'https://github.com/VTC88/dsh-Go-Lite'),
  ('about-upstream-repo', 'https://github.com/ccch1mneyyy/dsh-Go'),
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => AppLocale.use(AppLocale.zhCN));

  Future<void> pump(
    WidgetTester tester, {
    Locale locale = AppLocale.zhCN,
    Brightness brightness = Brightness.light,
    double scale = 1,
  }) async {
    AppLocale.use(locale);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: withTestFonts(buildLightTheme()),
          darkTheme: withTestFonts(buildDarkTheme()),
          themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
          locale: locale,
          supportedLocales: AppLocale.supported,
          localizationsDelegates: L10n.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: const AboutPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> scrollIntoView(WidgetTester tester, Finder finder) async {
    if (finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(finder, 250, scrollable: find.byType(Scrollable).first);
    }
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  for (final locale in AppLocale.supported) {
    for (final brightness in Brightness.values) {
      testWidgets('author profiles fit 360dp at 1.3x in $locale $brightness', (tester) async {
        await pump(tester, locale: locale, brightness: brightness, scale: 1.3);
        final english = locale == AppLocale.en;
        expect(find.text(installedVersionLabel()), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-star')), findsNothing);
        expect(find.text(english ? 'About DSH Lite' : '关于 DSH Lite'), findsWidgets);

        final liteRepo = find.byKey(const ValueKey('about-lite-repo'));
        await scrollIntoView(tester, liteRepo);
        expect(find.text('https://github.com/VTC88/dsh-Go-Lite'), findsOneWidget);
        final upstreamRepo = find.byKey(const ValueKey('about-upstream-repo'));
        await scrollIntoView(tester, upstreamRepo);
        expect(find.text('https://github.com/ccch1mneyyy/dsh-Go'), findsOneWidget);
        for (final (key, _) in _projectLinks) {
          final row = find.byKey(ValueKey(key));
          await scrollIntoView(tester, row);
          expect(tester.getSize(row).height, greaterThanOrEqualTo(64));
          expect(tester.widget<SettingsTile>(row).onTap, isNotNull);
          expect(tester.takeException(), isNull, reason: 'No overflow at $key');
        }

        final authorHeading = find.text(english ? 'Original author of DSH Go' : 'DSH Go 原作者');
        await scrollIntoView(tester, authorHeading);
        expect(authorHeading, findsOneWidget);
        expect(find.text('ccch1mneyyy'), findsOneWidget);
        expect(find.text('chimneys.ai'), findsOneWidget);
        expect(find.text('ccchimneyyy'), findsOneWidget);
        expect(find.text('@cccch1mneyyyy'), findsOneWidget);
        expect(find.text('@ccch1mneyyy'), findsOneWidget);
        expect(find.text(english ? 'Personal website' : '个人网站'), findsOneWidget);
        expect(find.text(english ? 'Bilibili profile' : 'B站主页'), findsOneWidget);
        expect(find.text(english ? 'X profile' : 'X 主页'), findsOneWidget);
        expect(find.text(english ? 'GitHub profile' : 'GitHub 主页'), findsOneWidget);

        for (final (key, _) in _profiles) {
          final row = find.byKey(ValueKey(key));
          await scrollIntoView(tester, row);
          expect(tester.getSize(row).height, greaterThanOrEqualTo(64));
          expect(tester.widget<SettingsTile>(row).onTap, isNotNull);
          expect(tester.takeException(), isNull, reason: 'No overflow at $key');
        }
        final license = find.text(
          english
              ? 'DSH Lite is based on upstream DSH Go and released under the GNU AGPL-3.0 license.'
              : 'DSH Lite 基于上游 DSH Go 修改，按 GNU AGPL-3.0 协议开源。',
        );
        await scrollIntoView(tester, license);
        expect(license, findsOneWidget);
        final disclaimer = find.text(
          english ? 'Built on DeepSeek Harness · Unofficial DeepSeek app' : '基于 DeepSeek Harness 构建 · 非 DeepSeek 官方应用',
        );
        await scrollIntoView(tester, disclaimer);
        expect(disclaimer.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('profiles are announced as actionable links', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await pump(tester, locale: AppLocale.en);
      for (final (key, _) in [..._projectLinks, ..._profiles]) {
        final row = find.byKey(ValueKey(key));
        await scrollIntoView(tester, row);
        final node = tester.getSemantics(row);
        expect(node.flagsCollection.isLink, isTrue);
        expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      }
    } finally {
      semantics.dispose();
    }
  });
}
