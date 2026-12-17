// Signals for the live activity (lib/notify/live_activity.dart): every
// running conversation and every request waiting on the person across the
// on-device engine and the active remote host.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/bots_state.dart' show dsBotSessionFilterProvider;
import '../state/connection_state.dart';
import '../state/hosts_state.dart';
import '../state/session_attention_state.dart';
import 'chat_alerts.dart';

/// The clock used by run tracking (tests drive it by hand).
final liveClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// A conversation on a host.
@immutable
class LiveTarget {
  const LiveTarget(this.host, this.sessionId);

  final HostRef host;
  final String sessionId;

  Map<String, Object?> toMap() => {'host': host.encode(), 'sessionId': sessionId};

  @override
  bool operator ==(Object other) => other is LiveTarget && other.host == host && other.sessionId == sessionId;

  @override
  int get hashCode => Object.hash(host, sessionId);

  @override
  String toString() => 'LiveTarget(${host.kind.name}:${host.id}/$sessionId)';
}

/// A running conversation (or subagent) on some host.
@immutable
class LiveRun {
  const LiveRun(this.host, this.sessionId, {this.subagent = false, String? root, this.since, this.title})
    : root = root ?? sessionId;

  final HostRef host;
  final String sessionId;
  final bool subagent;

  /// The top-level conversation (itself unless a subagent).
  final String root;

  /// When it was last seen starting (the most recently active one wins).
  final DateTime? since;

  /// The top-level conversation's title, unmasked; null until the host listed it.
  final String? title;

  @override
  bool operator ==(Object other) =>
      other is LiveRun &&
      other.host == host &&
      other.sessionId == sessionId &&
      other.subagent == subagent &&
      other.root == root &&
      other.since == since &&
      other.title == title;

  @override
  int get hashCode => Object.hash(host, sessionId, subagent, root, since, title);
}

/// Something waiting on the person: an approval or a question.
@immutable
class LivePending {
  const LivePending({
    required this.host,
    required this.sessionId,
    required this.key,
    this.question = false,
    this.approvable = true,
    this.syntheticKey = false,
    this.detail,
  });

  final HostRef host;

  /// The top-level conversation.
  final String sessionId;

  /// The request's identity (its eventId, or a synthetic kind fallback when
  /// derived only from [pendingInteractionsProvider]).
  final String key;
  final bool question;

  /// True when this pending request is an inline-approvable tool approval.
  final bool approvable;

  /// True when [key] is a synthetic fallback label rather than a real host eventId.
  final bool syntheticKey;

  /// Optional masked one-line preview of what waits on the person.
  final String? detail;

  /// Real host eventId; null when [syntheticKey] is true or [key] is empty.
  String? get realEventId => syntheticKey || key.isEmpty ? null : key;

  String get id => '${host.kind.name}:${host.id}|$sessionId|$key';

  LiveTarget get target => LiveTarget(host, sessionId);

  @override
  bool operator ==(Object other) =>
      other is LivePending &&
      other.host == host &&
      other.sessionId == sessionId &&
      other.key == key &&
      other.question == question &&
      other.approvable == approvable &&
      other.syntheticKey == syntheticKey &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(host, sessionId, key, question, approvable, syntheticKey, detail);
}

/// The level signals at one moment.
@immutable
class LiveSignals {
  const LiveSignals({this.runs = const [], this.pending = const []});

  /// Every running conversation and subagent on every connected host.
  final List<LiveRun> runs;

  /// Everything waiting on the person, by top-level conversation.
  final List<LivePending> pending;
}

// ── What runs where ──────────────────────────────────────────────────────────

typedef _Lineage = ({String? title, bool isSubagent, String? parentSessionId});

_Lineage _lineage(SessionSummary s) => (title: s.title, isSubagent: s.isSubagent, parentSessionId: s.parentSessionId);

/// Running conversations and subagents of one host, from its `$events`
/// (status edges) and `session/list` (lineage).
class _HostRuns {
  _HostRuns(this.host, this.client, this.clock, this.onChange) {
    _sub = client.hostEvents.listen(_onEvent, onError: (_) {});
    if (client.mux.generation != null) unawaited(_list());
  }

  final HostRef host;
  final DshClient client;
  final DateTime Function() clock;
  final void Function() onChange;
  late final StreamSubscription<HostEvent> _sub;
  final Map<String, _Lineage> _info = {};
  final Map<String, DateTime?> _running = {};
  bool _disposed = false;
  bool _listing = false;
  int _readyEpoch = 0;
  bool _listAgain = false;
  final _statusDuringList = <String>{};
  final _infoDuringList = <String>{};

  String _root(String id) {
    var current = id;
    for (var depth = 0; depth < 8; depth++) {
      final parent = _info[current]?.parentSessionId;
      if (!(_info[current]?.isSubagent ?? false) || parent == null || parent.isEmpty) return current;
      current = parent;
    }
    return current;
  }

  List<LiveRun> get runs => [
    for (final MapEntry(:key, :value) in _running.entries)
      LiveRun(
        host,
        key,
        subagent: _info[key]?.isSubagent ?? false,
        root: _root(key),
        since: value,
        title: _info[_root(key)]?.title,
      ),
  ];

  void _onEvent(HostEvent event) {
    if (_disposed) return;
    switch (event) {
      case HostReadyEvent():
        _readyEpoch++;
        if (_listing) {
          _listAgain = true;
        } else {
          unawaited(_list());
        }
      case SessionStatusEvent(:final sessionId, :final running):
        // Even an idempotent false edge is newer than an in-flight list.
        if (_listing) _statusDuringList.add(sessionId);
        if (running == _running.containsKey(sessionId)) return;
        if (running) {
          _running[sessionId] = clock();
        } else {
          _running.remove(sessionId);
        }
        if (!_info.containsKey(sessionId)) unawaited(_list());
        onChange();
      case SessionAddedEvent(:final summary):
        if (_listing) _infoDuringList.add(summary.sessionId);
        _info[summary.sessionId] = _lineage(summary);
      case SessionRemovedEvent(:final sessionId):
        if (_listing) {
          _statusDuringList.add(sessionId);
          _infoDuringList.add(sessionId);
        }
        _info.remove(sessionId);
        if (_running.containsKey(sessionId)) {
          _running.remove(sessionId);
          onChange();
        }
      default:
        break;
    }
  }

  Future<void> _list() async {
    if (_disposed || _listing) return;
    _listing = true;
    final readyEpoch = _readyEpoch;
    _statusDuringList.clear();
    _infoDuringList.clear();
    try {
      final list = await client.listSessions();
      if (_disposed || readyEpoch != _readyEpoch) return;
      // Merge the snapshot only for fields untouched by newer stream edges.
      // Tombstones stay in the sets until this request finishes, so a removal
      // or an already-false status cannot be resurrected by its old response.
      final changedInfo = {
        for (final id in _infoDuringList)
          if (_info.containsKey(id)) id: _info[id]!,
      };
      final changedStatus = {
        for (final id in _statusDuringList)
          if (_running.containsKey(id)) id: _running[id],
      };
      _info
        ..clear()
        ..addEntries(
          list.where((s) => !_infoDuringList.contains(s.sessionId)).map((s) => MapEntry(s.sessionId, _lineage(s))),
        )
        ..addAll(changedInfo);
      final was = {..._running};
      _running
        ..clear()
        ..addEntries([
          for (final s in list)
            if (s.running && !_statusDuringList.contains(s.sessionId))
              MapEntry(s.sessionId, was[s.sessionId] ?? s.updatedAt),
        ])
        ..addAll(changedStatus);
      onChange();
    } catch (_) {
      // Unreachable for now: what we knew stays.
    } finally {
      _listing = false;
      _statusDuringList.clear();
      _infoDuringList.clear();
      if (_listAgain && !_disposed) {
        _listAgain = false;
        unawaited(_list());
      }
    }
  }

  void dispose() {
    _disposed = true;
    unawaited(_sub.cancel());
  }
}

/// Every running conversation and subagent on the on-device engine and the
/// active remote host.
class LiveRunsController extends Notifier<List<LiveRun>> {
  final Map<HostRef, _HostRuns> _hosts = {};
  bool _built = false;

  @override
  List<LiveRun> build() {
    _built = false;
    ref.onDispose(() {
      for (final h in _hosts.values) {
        h.dispose();
      }
      _hosts.clear();
    });
    ref.listen(localConnectionProvider, (_, next) => _attach(HostRef.local, next.value), fireImmediately: true);
    ref.listen(activeConnectionProvider, (_, next) {
      final conn = next.value;
      final host = conn == null || conn.isLocal ? null : ref.read(activeHostProvider);
      for (final other in [..._hosts.keys]) {
        if (!other.isLocal && other != host) _attach(other, null);
      }
      if (host != null && !host.isLocal) _attach(host, conn);
    }, fireImmediately: true);
    _built = true;
    return _collect();
  }

  void _attach(HostRef host, HostConnection? connection) {
    final current = _hosts[host];
    if (current != null && identical(current.client, connection?.client)) return;
    current?.dispose();
    _hosts.remove(host);
    if (connection != null) {
      _hosts[host] = _HostRuns(host, connection.client, ref.read(liveClockProvider), _changed);
    }
    _changed();
  }

  List<LiveRun> _collect() => [for (final h in _hosts.values) ...h.runs];

  void _changed() {
    if (!_built) return;
    final next = _collect();
    if (next.length != state.length || !next.toSet().containsAll(state)) state = next;
  }
}

final liveRunsProvider = NotifierProvider<LiveRunsController, List<LiveRun>>(LiveRunsController.new);

// ── Pending requests ─────────────────────────────────────────────────────────

const _inlineApprovableTools = {'bash', 'pwsh', 'write', 'edit', 'str_replace_editor', 'web_fetch'};

bool _isPlanReview(UserQuestionRequest request) => request.questions.any((q) => q.intent?['kind'] == 'plan-review');

/// Pending approvals and questions on one host, with real host `eventId`s and
/// subagent-to-root lineage resolution.
class _HostPending {
  _HostPending(this.host, this.client, this.settle, this.onChange) {
    _sub = client.hostEvents.listen(_onEvent, onError: (_) {});
    _refresh();
  }

  final HostRef host;
  final DshClient client;
  final Duration settle;
  final void Function() onChange;
  late final StreamSubscription<HostEvent> _sub;
  final Map<String, _Lineage> _info = {};
  final Set<String> _ripe = {};
  final Map<String, Timer> _timers = {};
  List<LivePending> _pending = const [];
  bool _disposed = false;
  bool _listing = false;

  List<LivePending> get pending => _pending;

  String _root(String id) {
    var current = id;
    for (var depth = 0; depth < 8; depth++) {
      final parent = _info[current]?.parentSessionId;
      if (!(_info[current]?.isSubagent ?? false) || parent == null || parent.isEmpty) return current;
      current = parent;
    }
    return current;
  }

  void _onEvent(HostEvent event) {
    if (_disposed) return;
    switch (event) {
      case ApprovalRequestedEvent() || UserQuestionRequestedEvent() || HostRequestCancelledEvent() || HostReadyEvent():
        _refresh();
      case SessionAddedEvent(:final summary):
        _info[summary.sessionId] = _lineage(summary);
        if (_pending.isNotEmpty) _refresh();
      case SessionRemovedEvent(:final sessionId):
        _info.remove(sessionId);
        _refresh();
      default:
        break;
    }
  }

  void _refresh() {
    if (_disposed) return;
    final live = <String>{};
    final out = <LivePending>[];
    var needLineage = false;
    for (final event in client.mux.pendingRequests) {
      final String eventId;
      final String sessionId;
      final bool question;
      final bool approvable;
      final String? detail;
      switch (event) {
        case ApprovalRequestedEvent(:final request):
          eventId = request.eventId;
          sessionId = request.sessionId;
          question = false;
          approvable = request.callId != null && _inlineApprovableTools.contains(request.toolName);
          detail = approvalText(request);
        case UserQuestionRequestedEvent(:final request):
          eventId = request.eventId;
          sessionId = request.sessionId;
          final plan = _isPlanReview(request);
          question = !plan;
          approvable = false;
          detail = plan ? null : questionText(request);
        default:
          continue;
      }
      if (eventId.isEmpty) continue;
      live.add(eventId);
      if (!_info.containsKey(sessionId)) needLineage = true;
      if (settle > Duration.zero && !_ripe.contains(eventId)) {
        _timers.putIfAbsent(
          eventId,
          () => Timer(settle, () {
            _timers.remove(eventId);
            _ripe.add(eventId);
            _refresh();
          }),
        );
        continue;
      }
      out.add(
        LivePending(
          host: host,
          sessionId: _root(sessionId),
          key: eventId,
          question: question,
          approvable: approvable,
          detail: detail,
        ),
      );
    }
    _ripe.retainAll(live);
    for (final id in [..._timers.keys]) {
      if (!live.contains(id)) _timers.remove(id)?.cancel();
    }
    if (needLineage && live.isNotEmpty && client.mux.generation != null) {
      unawaited(_list());
    }
    if (out.length != _pending.length || !out.toSet().containsAll(_pending)) {
      _pending = out;
      onChange();
    }
  }

  Future<void> _list() async {
    if (_disposed || _listing) return;
    _listing = true;
    try {
      for (final s in await client.listSessions()) {
        if (_disposed) return;
        _info[s.sessionId] = _lineage(s);
      }
      if (!_disposed) _refresh();
    } catch (_) {
      // Unreachable for now: raw session id remains usable until lineage arrives.
    } finally {
      _listing = false;
    }
  }

  void dispose() {
    _disposed = true;
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    unawaited(_sub.cancel());
  }
}

/// Pending approvals and questions across the on-device engine and the active
/// remote host, preserving real host `eventId`s.
class LivePendingController extends Notifier<List<LivePending>> {
  final Map<HostRef, _HostPending> _hosts = {};
  bool _built = false;

  @override
  List<LivePending> build() {
    _built = false;
    final settle = ref.watch(pendingSettleProvider);
    ref.onDispose(() {
      for (final h in _hosts.values) {
        h.dispose();
      }
      _hosts.clear();
    });
    ref.listen(localConnectionProvider, (_, next) => _attach(HostRef.local, next.value, settle), fireImmediately: true);
    ref.listen(activeConnectionProvider, (_, next) {
      final conn = next.value;
      final host = conn == null || conn.isLocal ? null : ref.read(activeHostProvider);
      for (final other in [..._hosts.keys]) {
        if (!other.isLocal && other != host) _attach(other, null, settle);
      }
      if (host != null && !host.isLocal) _attach(host, conn, settle);
    }, fireImmediately: true);
    _built = true;
    return _collect();
  }

  void _attach(HostRef host, HostConnection? connection, Duration settle) {
    final current = _hosts[host];
    if (current != null && identical(current.client, connection?.client)) return;
    current?.dispose();
    _hosts.remove(host);
    if (connection != null) {
      _hosts[host] = _HostPending(host, connection.client, settle, _changed);
    }
    _changed();
  }

  List<LivePending> _collect() => [for (final h in _hosts.values) ...h.pending];

  void _changed() {
    if (!_built) return;
    final next = _collect();
    if (next.length != state.length || !next.toSet().containsAll(state)) state = next;
  }
}

final livePendingProvider = NotifierProvider<LivePendingController, List<LivePending>>(LivePendingController.new);

/// What waits on the person across hosts, falling back to
/// [pendingInteractionsProvider] when only it is populated (unit/golden tests).
final liveWaitingProvider = Provider<List<LivePending>>((ref) {
  final host = ref.watch(activeHostProvider);
  final hostPending = ref.watch(livePendingProvider);
  final pending = ref.watch(pendingInteractionsProvider);
  final out = [...hostPending];
  final covered = <(HostRef, String)>{for (final p in hostPending) (p.host, p.sessionId)};
  for (final MapEntry(:key, :value) in pending.entries) {
    if (covered.contains((host, key))) continue;
    out.add(
      LivePending(
        host: host,
        sessionId: key,
        key: value.name,
        question: value == PendingKind.question,
        approvable: false,
        syntheticKey: true,
      ),
    );
  }
  return out;
});

/// All signals for the live activity, excluding DS Bot's own conversations.
final liveSignalsProvider = Provider<LiveSignals>((ref) {
  final skipDsBot = ref.watch(dsBotSessionFilterProvider);
  final runs = [
    for (final r in ref.watch(liveRunsProvider))
      if (!skipDsBot(r.host, r.sessionId) && !skipDsBot(r.host, r.root)) r,
  ];
  final pending = [
    for (final p in ref.watch(liveWaitingProvider))
      if (!skipDsBot(p.host, p.sessionId)) p,
  ];
  return LiveSignals(runs: runs, pending: pending);
});
