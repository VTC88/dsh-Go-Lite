// Keeps the live activity (lib/notify/live_activity.dart) fed: what runs and
// what waits on the person, pushed to `dsh/notify` whenever it changes.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import '../notify/live_activity.dart';
import '../notify/live_signals.dart';
import 'android_features.dart';
import 'appearance_state.dart';
import 'locale_state.dart';
import 'notify_state.dart';

export '../notify/live_activity.dart';

/// Titles seen running, so a card keeps its name.
final _liveTitlesProvider = Provider<Map<LiveTarget, String>>((ref) => <LiveTarget, String>{});

/// What the live activity shows now; null: nothing.
final liveActivityProvider = Provider<LiveActivity?>((ref) {
  ref.watch(appLanguageProvider);
  final signals = ref.watch(liveSignalsProvider);
  final titles = ref.watch(_liveTitlesProvider);
  learnLiveTitles(titles, signals.runs);
  return liveActivityOf(
    runs: signals.runs,
    pending: signals.pending,
  );
});

/// What `dsh/notify` is told: off with notifications or the switch, else the
/// activity.
final livePushProvider = Provider<LivePush>((ref) {
  ref.watch(appLanguageProvider);
  final os = ref.watch(operatingSystemProvider);
  final enabled = ref.watch(notifyPrefsProvider.select((p) => p.enabled && p.live));
  final activity = enabled ? ref.watch(liveActivityProvider) : null;
  final hasActiveRuns = enabled
      ? (activity?.hasActiveRuns ?? ref.watch(liveSignalsProvider.select((s) => s.runs.isNotEmpty)))
      : false;
  final accentArgb = os == 'android' ? ref.watch(accentProvider).seed.toARGB32() : null;
  final locale = AppLocale.isEnglish ? 'en' : 'zh';
  return LivePush(
    enabled: enabled,
    activity: activity,
    focusChip: activity?.focusChip,
    requestId: activity?.requestId,
    approveLabel: activity?.approveLabel,
    declineLabel: activity?.declineLabel,
    hasActiveRuns: hasActiveRuns,
    canStop: false,
    accentArgb: accentArgb,
    badgeCount: activity?.badgeCount,
    locale: locale,
  );
});

/// What iOS draws besides the [LivePush]: the theme's accent (light, dark)
/// and locale.
typedef IosLive = ({LivePush push, int tint, int tintDark, bool canStop, String locale});

final iosLiveProvider = Provider<IosLive>((ref) {
  ref.watch(appLanguageProvider);
  final push = ref.watch(livePushProvider);
  final accent = ref.watch(accentProvider);
  return (
    push: push,
    tint: accent.seed.toARGB32(),
    tintDark: accent.seedDark.toARGB32(),
    canStop: false,
    locale: AppLocale.isEnglish ? 'en' : 'zh',
  );
});

/// Watch it to keep the live activity fed (in both 原生 and 网页 modes). Equal
/// pushes are not sent twice.
final liveActivityBridgeProvider = Provider<void>((ref) {
  final os = ref.read(operatingSystemProvider);
  if (os == 'ios') {
    final sender = _IosLiveSender(ref);
    ref.listen<IosLive>(iosLiveProvider, (previous, next) {
      if (previous != next) sender.send(next);
    }, fireImmediately: true);
    return;
  }
  // Only OH owns an ordinary fallback here. Android keeps its original
  // native live-activity lifecycle and receives no extra disposal message.
  if (os == 'ohos') {
    final channel = ref.read(notifyChannelProvider);
    ref.onDispose(() => unawaited(channel.live(const LivePush(enabled: false))));
  }
  ref.listen<LivePush>(livePushProvider, (previous, next) {
    if (previous == next) return;
    unawaited(ref.read(notifyChannelProvider).live(next));
  }, fireImmediately: true);
});

/// One push at a time, in order: a slow older push can't land on a newer one.
class _IosLiveSender {
  _IosLiveSender(this.ref);

  final Ref ref;
  Future<void> _tail = Future.value();

  void send(IosLive live) => _tail = _tail.then((_) => _send(live)).catchError((Object _) {});

  Future<void> _send(IosLive live) async {
    if (!ref.mounted) return;
    final push = live.push;
    final activity = push.activity;
    final l10n = appL10n;
    await ref.read(notifyChannelProvider).liveWith(push, {
      'tint': live.tint,
      'tintDark': live.tintDark,
      'canStop': live.canStop,
      'locale': live.locale,
      'hasActiveRuns': push.hasActiveRuns ?? activity?.hasActiveRuns ?? false,
      'requestId': ?activity?.requestId,
      'approveLabel': ?activity?.approveLabel,
      'declineLabel': ?activity?.declineLabel,
      'badgeCount': ?activity?.badgeCount,
      'labels': {'stop': l10n.liveStop, 'stale': l10n.liveStale},
      'artKey': null,
      'artPixel': false,
    });
  }
}

/// What the phone offers; re-read with `ref.invalidate` when the app comes back.
final liveSystemStatusProvider = FutureProvider<LiveSystemStatus>(
  (ref) => ref.watch(notifyChannelProvider).liveStatus(fresh: true),
);
