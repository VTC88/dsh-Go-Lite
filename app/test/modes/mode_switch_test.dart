import 'package:dsh_app/state/ui_mode_state.dart';
import 'package:dsh_app/ui/modes/mode_switch.dart';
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

void main() {
  testWidgets('the drawer key switches straight to the official web interface', (tester) async {
    SharedPreferences.setMockInitialValues({UiModeController.key: 'native'});
    await tester.pumpWidget(_app(const Scaffold(body: Center(child: WebSwitchKey()))));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('mode-key')), findsOneWidget);
    expect(find.text('网页版'), findsNothing, reason: 'no one-option mode sheet');
    await tester.tap(find.byKey(const ValueKey('mode-key')));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(tester.element(find.byType(WebSwitchKey)));
    expect(container.read(uiModeProvider).mode, UiMode.web);
    expect((await SharedPreferences.getInstance()).getString(UiModeController.key), 'web');
  });
}
