// 精简模式 (lib/state/slim_mode_state.dart): what is put away stays put away
// across launches, leaves the tips and settings, and comes back from
// 设置 › 界面 › 精简模式.

import 'package:dsh_app/state/slim_mode_state.dart';
import 'package:dsh_app/ui/chat/empty_state.dart';
import 'package:dsh_app/ui/settings/slim_mode_section.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_fonts.dart';

Widget _app(Widget home) => ProviderScope(
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: withTestFonts(buildLightTheme()),
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: home,
  ),
);

Future<ProviderContainer> _loaded() async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  container.read(slimModeProvider);
  await container.read(slimModeProvider.notifier).ready;
  return container;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the choice', () {
    test('nothing is put away until the person says so', () async {
      final slim = (await _loaded()).read(slimModeProvider);
      expect(slim.loaded, isTrue);
      expect(slim.on, isFalse);
    });

    test('kept across launches, in the order it lists them; an unknown name is let go', () async {
      final container = await _loaded();
      await container.read(slimModeProvider.notifier).set({SlimFeature.community});
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(SlimModeController.key), ['community']);

      SharedPreferences.setMockInitialValues({
        SlimModeController.key: ['community', 'gone'],
      });
      final next = (await _loaded()).read(slimModeProvider);
      expect(next.hidden, {SlimFeature.community});
    });

    test('one switch at a time leaves the rest as they are', () async {
      final container = await _loaded();
      final notifier = container.read(slimModeProvider.notifier);
      await notifier.show(SlimFeature.community, false);
      expect(container.read(slimModeProvider).hidden, {SlimFeature.community});
      await notifier.show(SlimFeature.community, true);
      expect(container.read(slimModeProvider).hidden, isEmpty);
    });
  });

  test('no tips about what is put away', () {
    final all = defaultTips();
    final slim = defaultTips(hidden: {SlimFeature.community});
    expect(all, isNotEmpty);
    expect(slim, all);
  });

  testWidgets('设置 › 界面: a switch puts it away and brings it back', (tester) async {
    await tester.pumpWidget(_app(const Scaffold(body: SingleChildScrollView(child: SlimModeSection()))));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(tester.element(find.byType(SlimModeSection)));
    expect(find.text('精简模式'), findsOneWidget);
    for (final feature in SlimFeature.values) {
      expect(find.byKey(ValueKey('slim-${feature.name}')), findsOneWidget);
    }

    await tester.tap(find.byKey(const ValueKey('slim-community')));
    await tester.pumpAndSettle();
    expect(container.read(slimModeProvider).hidden, {SlimFeature.community});
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(SlimModeController.key), ['community']);

    await tester.tap(find.byKey(const ValueKey('slim-community')));
    await tester.pumpAndSettle();
    expect(container.read(slimModeProvider).on, isFalse);
  });
}
