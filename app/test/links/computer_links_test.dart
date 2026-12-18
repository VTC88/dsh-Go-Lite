import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/links/computer_links.dart';
import 'package:dsh_app/links/link_router.dart';
import 'package:dsh_app/ui/remote/pairing_page.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_remote/dsh_remote.dart' show GatewayPairLink, X25519KeyPair;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('dshlite://pair reaches the pairing confirmation page and rejects invalid links', (tester) async {
    final incoming = StreamController<Uri>.broadcast();
    final router = LinkRouter(incoming.stream);
    final unregister = registerComputerLinks(router);
    addTearDown(() {
      unregister();
      router.dispose();
      incoming.close();
    });

    final key = X25519KeyPair.generate().publicKeyBase64Url;
    final secret = base64Url.encode(List<int>.generate(16, (i) => i + 1)).replaceAll('=', '');
    final validLite = GatewayPairLink(
      key: key,
      secret: secret,
      name: 'My Mac',
      addresses: const ['192.168.1.10:47116'],
    ).toUri(scheme: 'dshlite');

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildLightTheme(),
          home: Builder(
            builder: (context) {
              router.attach(context, toast: (_) {});
              return const Scaffold(body: Text('home'));
            },
          ),
        ),
      ),
    );

    // Invalid pair link does not push the pairing page.
    final badHandled = await router.open(Uri.parse('dshlite://pair?v=1&k=short&s=$secret'));
    await tester.pumpAndSettle();
    expect(badHandled, isFalse);
    expect(find.byType(RemotePairingPage), findsNothing);

    // Valid dshlite://pair opens RemotePairingPage with the parsed link.
    final handled = await router.open(validLite);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(handled, isTrue);
    expect(find.byType(RemotePairingPage), findsOneWidget);
  });
}
