// Switching 界面 (lib/state/ui_mode_state.dart) from the drawer: the native
// home goes straight to the official DSH Web, with no mode sheet in between.
// Back from the web page is its own handle (web_handle.dart).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/ui_mode_state.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// The drawer's key to the official DSH Web interface.
class WebSwitchKey extends ConsumerWidget {
  const WebSwitchKey({super.key, this.size = 36, this.tier = GlassTier.pill});

  final double size;
  final GlassTier tier;

  @override
  Widget build(BuildContext context, WidgetRef ref) => GlassIconButton(
    key: const ValueKey('mode-key'),
    icon: AppIcons.webApp,
    tooltip: context.l10n.webSwitchToWeb,
    size: size,
    tier: tier,
    onPressed: () => unawaited(ref.read(uiModeProvider.notifier).set(UiMode.web)),
  );
}
