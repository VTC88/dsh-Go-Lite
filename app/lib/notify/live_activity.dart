// The live activity (native: android/.../notify/LiveActivity.kt): one ongoing
// notification Android 16 promotes to a Live Update — the status bar chip, the
// top of the shade, the lock screen — and HyperOS, ColorOS and MagicOS draw in
// their islands.
//
// What it says comes from what runs and what waits on the person: every
// running conversation across connected hosts, or a pending approval / question.
// Phone control is added natively and outranks this.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';
import 'chat_alerts.dart' show alertTitle;
import 'live_signals.dart';

export 'live_signals.dart' show LivePending, LiveRun, LiveSignals, LiveTarget;

enum LiveKind { running, waiting, done, failed }

/// What the live activity says. Equal values are not pushed again.
@immutable
class LiveActivity {
  const LiveActivity({
    required this.kind,
    required this.title,
    required this.text,
    required this.chip,
    required this.publicText,
    required this.mood,
    this.since,
    this.target,
    this.eventId,
    this.focusChip,
    this.requestId,
    this.approveLabel,
    this.declineLabel,
    this.hasActiveRuns,
    this.badgeCount,
  });

  final LiveKind kind;

  /// The conversation's title, masked.
  final String title;
  final String text;

  /// A word or two for the chip and the island.
  final String chip;

  /// Ultra-short 2–5 char label for HyperOS Super Island bigIslandArea.
  final String? focusChip;

  /// The lock screen's line when it hides sensitive content.
  final String publicText;

  /// The visual state name carried to native (wire compatibility).
  final String mood;

  /// When the run started: the chip counts up from it.
  final DateTime? since;

  /// The conversation a tap opens.
  final LiveTarget? target;

  /// The request it waits on (real host eventId only; never synthetic).
  final String? eventId;

  /// Pending approval request ID when inline Allow/Deny actions are safe to offer.
  final String? requestId;
  final String? approveLabel;
  final String? declineLabel;

  /// True whenever ANY session is still running across connected hosts.
  final bool? hasActiveRuns;

  /// Extra concurrent active runs or pending items beyond the primary one (0 when single).
  final int? badgeCount;

  Map<String, Object?> toMap() => {
    'kind': kind.name,
    'title': title,
    'text': text,
    'chip': chip,
    'publicText': publicText,
    'mood': mood,
    'sinceMs': ?since?.millisecondsSinceEpoch,
    if (target case final target?) ...target.toMap(),
    'eventId': ?eventId,
    'focusChip': ?focusChip,
    'requestId': ?requestId,
    'approveLabel': ?approveLabel,
    'declineLabel': ?declineLabel,
    'hasActiveRuns': ?hasActiveRuns,
    'badgeCount': ?badgeCount,
  };

  @override
  bool operator ==(Object other) =>
      other is LiveActivity &&
      other.kind == kind &&
      other.title == title &&
      other.text == text &&
      other.chip == chip &&
      other.focusChip == focusChip &&
      other.publicText == publicText &&
      other.mood == mood &&
      other.since == since &&
      other.target == target &&
      other.eventId == eventId &&
      other.requestId == requestId &&
      other.approveLabel == approveLabel &&
      other.declineLabel == declineLabel &&
      other.hasActiveRuns == hasActiveRuns &&
      other.badgeCount == badgeCount;

  @override
  int get hashCode => Object.hash(
    kind,
    title,
    text,
    chip,
    focusChip,
    publicText,
    mood,
    since,
    target,
    eventId,
    requestId,
    approveLabel,
    declineLabel,
    hasActiveRuns,
    badgeCount,
  );

  @override
  String toString() => 'LiveActivity(${kind.name} "$title" · $text)';
}

/// What the live activity shows for [signals]; null: nothing is running and
/// nothing waits on the person.
///
/// [titles] holds the titles of conversations seen running (unmasked), so a
/// card keeps its name while its run settles.
LiveActivity? liveActivityOf({
  required List<LiveRun> runs,
  required List<LivePending> pending,
  Map<LiveTarget, String> titles = const {},
}) {
  final l10n = appL10n;
  final roots = {for (final r in runs) LiveTarget(r.host, r.root)};
  final running = roots.isNotEmpty;
  if (!running && pending.isEmpty) return null;

  DateTime? started(LiveTarget t) {
    DateTime? first;
    for (final r in runs) {
      final since = r.since;
      if (r.host != t.host || r.root != t.sessionId || since == null) continue;
      if (first == null || since.isBefore(first)) first = since;
    }
    return first;
  }

  String titleFor(LiveTarget t) {
    var title = titles[t];
    for (final r in runs) {
      final candidate = r.title;
      if (r.host == t.host && r.root == t.sessionId && candidate != null && candidate.trim().isNotEmpty) {
        title = candidate;
        break;
      }
    }
    return alertTitle(title);
  }

  LiveTarget runningTarget() {
    LiveRun? recent;
    for (final r in runs) {
      if (r.subagent) continue;
      if (recent == null || (r.since != null && (recent.since == null || r.since!.isAfter(recent.since!)))) {
        recent = r;
      }
    }
    return recent != null ? LiveTarget(recent.host, recent.root) : roots.first;
  }

  int badgeCountFor(LiveKind kind) => switch (kind) {
    LiveKind.done || LiveKind.failed => roots.length.clamp(0, 99),
    LiveKind.waiting => math
        .max(pending.length - 1, {...roots, for (final p in pending) p.target}.length - 1)
        .clamp(0, 99),
    LiveKind.running => (roots.length - 1).clamp(0, 99),
  };

  // More conversations than the one it names: 「· 3 个对话在跑」.
  String counted(String line) => roots.length > 1 ? '$line · ${l10n.liveRunsCount(roots.length)}' : line;

  if (pending.isNotEmpty) {
    final request = pending.first;
    final target = request.target;
    final question = request.question;
    final realEventId = request.realEventId;
    final requestId = !question && request.approvable ? realEventId : null;
    final detail = request.detail;
    final line = detail != null && detail.isNotEmpty
        ? detail
        : (question ? l10n.commonWaitingAnswer : l10n.commonWaitingApproval);
    return LiveActivity(
      kind: LiveKind.waiting,
      title: titleFor(target),
      text: counted(line),
      chip: question ? l10n.liveChipQuestion : l10n.liveChipApproval,
      focusChip: question ? l10n.liveFocusChipQuestion : l10n.liveFocusChipApproval,
      publicText: l10n.livePublicWaiting,
      mood: 'notification',
      since: started(target),
      target: target,
      eventId: realEventId,
      requestId: requestId,
      approveLabel: requestId != null ? l10n.liveApprove : null,
      declineLabel: requestId != null ? l10n.liveDecline : null,
      hasActiveRuns: running,
      badgeCount: badgeCountFor(LiveKind.waiting),
    );
  }

  final target = runningTarget();
  return LiveActivity(
    kind: LiveKind.running,
    title: titleFor(target),
    text: counted(l10n.liveWorking),
    chip: l10n.liveChipWorking,
    focusChip: l10n.liveFocusChipWorking,
    publicText: l10n.livePublicRunning,
    mood: 'working',
    since: started(target),
    target: target,
    hasActiveRuns: running,
    badgeCount: badgeCountFor(LiveKind.running),
  );
}

/// Remembers titles from [runs], newest last, keeping at most [max].
void learnLiveTitles(Map<LiveTarget, String> titles, List<LiveRun> runs, {int max = 32}) {
  for (final r in runs) {
    final title = r.title;
    if (title == null || title.trim().isEmpty) continue;
    final key = LiveTarget(r.host, r.root);
    titles.remove(key);
    titles[key] = title;
  }
  while (titles.length > max) {
    titles.remove(titles.keys.first);
  }
}
