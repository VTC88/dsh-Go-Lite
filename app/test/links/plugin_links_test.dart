// A plugin's page in the official market: `https://go.chimneys.ai/p/<encoded
// name>` and the same path coming back — as the web page's `dshlite://`
// hand-over or the https link itself — opening the plugin's detail sheet.

import 'package:dsh_app/links/app_links.dart';
import 'package:dsh_app/links/plugin_links.dart';
import 'package:dsh_app/state/plugins_state.dart';
import 'package:dsh_app/ui/plugins/plugin_detail_sheet.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/harness.dart';
import '../plugins/support/fake_plugin_host.dart';

void main() {
  group('the link', () {
    test('the package name is one encoded path segment', () {
      expect(marketPluginLink('@dsh-go/media'), 'https://go.chimneys.ai/p/%40dsh-go%2Fmedia');
      expect(marketPluginLink('dsh-approval-gate'), 'https://go.chimneys.ai/p/dsh-approval-gate');
    });

    test('https and dshlite:// on the share host, encoded or not, name the package', () {
      for (final (link, name) in [
        ('https://go.chimneys.ai/p/%40dsh-go%2Fmedia', '@dsh-go/media'),
        ('dshlite://go.chimneys.ai/p/%40dsh-go%2Fmedia', '@dsh-go/media'),
        ('dshlite://go.dshtui.com/p/@dsh-go/media', '@dsh-go/media'),
        ('https://GO.DSHTUI.COM/p/dsh-approval-gate/', 'dsh-approval-gate'),
        (marketPluginLink('@someone/dsh-weather'), '@someone/dsh-weather'),
      ]) {
        expect(marketPluginLinkName(Uri.parse(link)), name, reason: link);
      }
    });

    test('anything else is not a plugin link', () {
      for (final link in [
        'http://go.dshtui.com/p/dsh-media',
        'https://example.com/p/dsh-media',
        'https://go.dshtui.com/c/a1B2c3D4e5',
        'https://go.dshtui.com/p',
        'https://go.dshtui.com/p/a/b/c',
        'https://go.dshtui.com/p/Not%20A%20Package',
        'https://me@go.dshtui.com/p/dsh-media',
        'https://go.dshtui.com:8443/p/dsh-media',
        'dshlite://share/p/dsh-media',
      ]) {
        expect(marketPluginLinkName(Uri.parse(link)), isNull, reason: link);
      }
    });
  });

  group('opening', () {
    late AppLinks links;
    late LinkRouter router;
    late FakePluginCarrier carrier;
    late DshClient client;

    setUp(() {
      carrier = FakePluginCarrier();
      client = DshClient.withCarrier(carrier);
      carrier.handlers['pluginManager/listBundles'] = (_) => sampleBundles;
    });
    tearDown(() {
      router.dispose();
      links.dispose();
      client.close();
    });

    // The real LinkHost wiring, in a home route.
    Future<void> pumpHome(WidgetTester tester, {OfficialMarketFetcher? official}) async {
      // Register the stream inside the widget test's clock/zone: its handler
      // awaits the catalogue before scheduling the detail sheet.
      links = AppLinks();
      router = LinkRouter(links.links, grace: Duration.zero);
      usePhoneView(tester);
      await tester.pumpWidget(
        testApp(
          const Scaffold(body: LinkHost()),
          overrides: [
            ...pluginOverrides(fakeHost(client), official: official ?? () async => officialFixtureMarket()),
            linkRouterProvider.overrideWithValue(router),
          ],
        ),
      );
      await tester.pump();
    }

    testWidgets('the web page hand-over opens the official entry', (tester) async {
      await pumpHome(tester);
      links.add(Uri.parse('dshlite://go.dshtui.com/p/%40dsh-go%2Fmedia'));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byType(MarketPluginSheet), findsOneWidget);
      expect(tester.widget<MarketPluginSheet>(find.byType(MarketPluginSheet)).entry.name, '@dsh-go/media');
      expect(find.text('生图生视频'), findsOneWidget);
    });

    testWidgets('an https link opens it too; a plugin only dshfind lists opens from dshfind', (tester) async {
      await pumpHome(tester);
      expect(await router.open(Uri.parse('https://go.dshtui.com/p/novel-writer')), isTrue);
      await tester.pumpAndSettle();
      expect(tester.widget<MarketPluginSheet>(find.byType(MarketPluginSheet)).entry.name, 'novel-writer');
    });

    testWidgets('the official index unreachable: dshfind still answers', (tester) async {
      await pumpHome(tester, official: () async => throw const MarketFetchException('offline'));
      expect(await router.open(Uri.parse('https://go.dshtui.com/p/dsh-memory-lite')), isTrue);
      await tester.pumpAndSettle();
      expect(tester.widget<MarketPluginSheet>(find.byType(MarketPluginSheet)).entry.name, 'dsh-memory-lite');
    });

    testWidgets('a plugin neither market lists: one line, no sheet', (tester) async {
      await pumpHome(tester);
      expect(await router.open(Uri.parse('dshlite://go.dshtui.com/p/nope')), isTrue);
      await tester.pumpAndSettle();
      expect(find.byType(MarketPluginSheet), findsNothing);
      expect(find.text('插件市场里没有 nope'), findsOneWidget);
    });
  });
}
