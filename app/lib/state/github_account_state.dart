// GitHub account for reading private pull requests (`repo` scope). Only this
// file touches the token: it lives in secure storage and reaches
// `pullRequestProvider` as an opaque credential object, never as display text.
//
//   restoring ─► signedOut ─startSignIn()─► awaitingCode ─approved─► signedIn
//                   ▲  ◄── cancelSignIn() / expired / denied ──┘          │
//                   └──────────────── signOut() / markInvalid() ◄──────────┘
//
// Signing out forgets the token on this phone; revoking the App's access is
// done on GitHub.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../remote/secret_store.dart' show SecretStore;
import '../secrets/secure_storage.dart';

enum GitHubAccountPhase { restoring, signedOut, awaitingCode, signedIn }

/// Why the last sign-in attempt ended without an account.
enum GitHubAccountError { expired, denied, network, unconfigured }

/// Compared by identity: a new sign-in is a new account session even for the
/// same GitHub user, so nothing captured for the old token carries over.
class GitHubAccountCredential {
  const GitHubAccountCredential(this.token);
  final String token;
  @override
  String toString() => 'GitHubAccountCredential(redacted)';
}

class GitHubAccountState {
  const GitHubAccountState({
    required this.phase,
    this.userCode,
    this.verificationUri,
    this.expiresAt,
    this.id,
    this.login,
    this.credential,
    this.error,
  });

  final GitHubAccountPhase phase;

  /// While [GitHubAccountPhase.awaitingCode]: what to type, and where.
  final String? userCode;
  final Uri? verificationUri;
  final DateTime? expiresAt;

  /// While [GitHubAccountPhase.signedIn].
  final int? id;
  final String? login;
  final GitHubAccountCredential? credential;

  /// The last failed attempt; cleared when the next one starts.
  final GitHubAccountError? error;
}

class _SecureAccountStore implements SecretStore {
  const _SecureAccountStore();
  static const _storage = AppSecureStorage();
  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Tests use MemorySecretStore.
final githubAccountStoreProvider = Provider<SecretStore>((ref) => const _SecureAccountStore());

class GitHubAuthException implements Exception {
  const GitHubAuthException(this.code, {this.unconfigured = false});
  final String code;
  final bool unconfigured;
  @override
  String toString() => 'GitHubAuthException($code)';
}

final _oauthClientPattern = RegExp(r'^[A-Za-z0-9._-]{1,64}$');
final _tokenPattern = RegExp(r'^[A-Za-z0-9_]{1,255}$');
final _userPattern = RegExp(r'^[A-Za-z0-9-]{1,39}$');

/// GitHub's OAuth device flow for the pull-request account, plus the public
/// client id the services endpoint hands the app.
class GitHubDeviceFlow {
  GitHubDeviceFlow({Future<Map<String, Object?>> Function(String method, Uri url, {Map<String, String> headers, List<int>? body})? request})
    : _request = request ?? _httpRequest;

  final Future<Map<String, Object?>> Function(
    String method,
    Uri url, {
    Map<String, String> headers,
    List<int>? body,
  }) _request;

  static final _web = Uri.parse('https://github.com');
  static final _api = Uri.parse('https://api.github.com');
  static const _servicesOrigin = 'https://go.chimneys.ai';
  static const _version = {'x-github-api-version': '2022-11-28', 'accept': 'application/vnd.github+json'};

  static Future<Map<String, Object?>> _httpRequest(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    List<int>? body,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(seconds: 5)
      ..userAgent = 'dsh-app';
    try {
      final request = method == 'POST' ? await client.postUrl(url) : await client.getUrl(url);
      request.followRedirects = false;
      headers.forEach(request.headers.set);
      if (body != null) {
        request.contentLength = body.length;
        request.add(body);
      }
      final response = await request.close().timeout(const Duration(seconds: 30));
      final text = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 20));
      if (text.length > 512 * 1024) throw const HttpException('response too large');
      final decoded = jsonDecode(text);
      if (response.statusCode != 200 && response.statusCode != 400) {
        throw GitHubAuthException('http_${response.statusCode}');
      }
      if (decoded is! Map) throw const FormatException('not an object');
      return {for (final e in decoded.entries) '${e.key}': e.value};
    } on GitHubAuthException {
      rethrow;
    } on Object {
      throw const GitHubAuthException('network');
    } finally {
      client.close(force: true);
    }
  }

  /// The public OAuth app client id, fetched from the services endpoint (or
  /// the build-time define for self-hosted builds).
  Future<String?> clientId() async {
    const configured = String.fromEnvironment('DSH_GITHUB_CLIENT_ID');
    if (configured.isNotEmpty) return _oauthClientPattern.hasMatch(configured) ? configured : null;
    try {
      final map = await _request('GET', Uri.parse('$_servicesOrigin/api/workshop/v1/capabilities'), headers: const {});
      final account = map['account'];
      final id = account is Map ? account['clientId'] : null;
      return id is String && _oauthClientPattern.hasMatch(id) ? id : null;
    } on Object {
      return null;
    }
  }

  Future<({String deviceCode, String userCode, Uri verificationUri, Duration expiresIn, Duration interval})> requestCode(
    String clientId, {
    String scope = '',
  }) async {
    final m = await _form('/login/device/code', {'client_id': clientId, 'scope': scope});
    if (const {'incorrect_client_credentials', 'device_flow_disabled'}.contains(m['error'])) {
      throw const GitHubAuthException('unconfigured', unconfigured: true);
    }
    final device = m['device_code'];
    final user = m['user_code'];
    final expires = m['expires_in'];
    final interval = m['interval'] ?? 5;
    final verification = m['verification_uri'] is String ? Uri.tryParse(m['verification_uri'] as String) : null;
    if (device is! String ||
        device.isEmpty ||
        device.length > 255 ||
        user is! String ||
        !RegExp(r'^[A-Z0-9-]{1,32}$').hasMatch(user) ||
        verification == null ||
        verification.scheme != 'https' ||
        verification.host != 'github.com' ||
        verification.hasPort ||
        verification.userInfo.isNotEmpty ||
        expires is! int ||
        expires < 1 ||
        interval is! int ||
        interval < 1) {
      throw const GitHubAuthException('unavailable');
    }
    return (
      deviceCode: device,
      userCode: user,
      verificationUri: verification,
      expiresIn: Duration(seconds: expires),
      interval: Duration(seconds: interval),
    );
  }

  Future<({String status, String? token})> pollToken(
    String clientId,
    String deviceCode,
  ) async {
    final m = await _form('/login/oauth/access_token', {
      'client_id': clientId,
      'device_code': deviceCode,
      'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
    });
    final status = switch (m['error']) {
      'authorization_pending' => 'pending',
      'slow_down' => 'slow_down',
      'expired_token' => 'expired',
      'access_denied' => 'denied',
      null => 'token',
      _ => throw const GitHubAuthException('unavailable'),
    };
    if (status != 'token') return (status: status, token: null);
    final token = m['access_token'];
    if (token is! String || !_tokenPattern.hasMatch(token)) throw const GitHubAuthException('unavailable');
    return (status: status, token: token);
  }

  Future<({int id, String login})> user(String token) async {
    try {
      final m = await _request('GET', _api.resolve('/user'), headers: {
        'authorization': 'Bearer $token',
        ..._version,
      });
      final id = m['id'];
      final login = m['login'];
      if (id is! int || id < 1 || login is! String || !_userPattern.hasMatch(login)) {
        throw const GitHubAuthException('unavailable');
      }
      return (id: id, login: login);
    } on GitHubAuthException {
      rethrow;
    } on Object {
      throw const GitHubAuthException('network');
    }
  }

  Future<Map<String, Object?>> _form(String path, Map<String, String> fields) async {
    try {
      return await _request(
        'POST',
        _web.resolve(path),
        headers: const {'accept': 'application/json', 'content-type': 'application/x-www-form-urlencoded'},
        body: utf8.encode(Uri(queryParameters: fields).query),
      );
    } on GitHubAuthException {
      rethrow;
    } on Object {
      throw const GitHubAuthException('network');
    }
  }
}

final githubDeviceFlowProvider = Provider<GitHubDeviceFlow>((ref) => GitHubDeviceFlow());

/// The pause between token polls; tests can make it immediate.
final githubAccountWaitProvider = Provider<Future<void> Function(Duration)>(
  (ref) => (interval) => Future<void>.delayed(interval),
);

class GitHubAccountController extends Notifier<GitHubAccountState> {
  GitHubAccountController({this.storageKey = 'github.pulls.account.v1', this.scope = 'repo'});

  /// Where the account is kept, and the OAuth scopes it is asked for.
  final String storageKey, scope;

  /// Bumped by every start, cancel and sign-out, so a poll that is still
  /// running for an earlier attempt can tell it no longer applies.
  int _attempt = 0;

  static const _signedOut = GitHubAccountState(phase: GitHubAccountPhase.signedOut);

  Future<void>? _restoring;
  Future<void> get ready => _restoring ?? Future<void>.value();

  @override
  GitHubAccountState build() {
    _restoring = _restore(ref.read(githubAccountStoreProvider), _attempt);
    return const GitHubAccountState(phase: GitHubAccountPhase.restoring);
  }

  SecretStore get _store => ref.read(githubAccountStoreProvider);
  bool _live(int attempt) => ref.mounted && attempt == _attempt;

  /// Changes to the stored account, one after another: a cancelled attempt's
  /// write and its clean-up finish before a later attempt's write starts, so
  /// the clean-up can never delete what the later one saved.
  Future<void> _stored = Future<void>.value();
  Future<void> _inOrder(Future<void> Function() change) {
    final done = _stored.then((_) => change());
    _stored = done.catchError((Object _) {});
    return done;
  }

  Future<void> _restore(SecretStore store, int attempt) async {
    var next = _signedOut;
    try {
      final saved = jsonDecode(await store.read(storageKey) ?? 'null');
      if (saved case {'token': final String token, 'id': final int id, 'login': final String login}
          when _tokenPattern.hasMatch(token) && id > 0) {
        next = GitHubAccountState(
          phase: GitHubAccountPhase.signedIn,
          id: id,
          login: login,
          credential: GitHubAccountCredential(token),
        );
      }
    } on Object {
      // An unreadable record reads as signed out; the next sign-in replaces it.
    }
    if (_live(attempt)) state = next;
  }

  /// Asks GitHub for a code, shows it (awaitingCode), then polls until the
  /// person approves it in the browser. Returns once the attempt has ended.
  Future<void> startSignIn() async {
    if (state.phase == GitHubAccountPhase.signedIn || state.phase == GitHubAccountPhase.awaitingCode) return;
    final attempt = ++_attempt;
    state = _signedOut;
    final github = ref.read(githubDeviceFlowProvider);
    final wait = ref.read(githubAccountWaitProvider);
    final store = _store;
    try {
      final clientId = await github.clientId();
      if (!_live(attempt)) return;
      if (clientId == null) throw const GitHubAuthException('unconfigured', unconfigured: true);
      final code = await github.requestCode(clientId, scope: scope);
      if (!_live(attempt)) return;
      state = GitHubAccountState(
        phase: GitHubAccountPhase.awaitingCode,
        userCode: code.userCode,
        verificationUri: code.verificationUri,
        expiresAt: DateTime.now().add(code.expiresIn),
      );
      var interval = code.interval;
      while (true) {
        await wait(interval);
        if (!_live(attempt)) return;
        final poll = await github.pollToken(clientId, code.deviceCode);
        if (!_live(attempt)) return;
        switch (poll.status) {
          case 'pending':
            continue;
          case 'slow_down':
            interval += const Duration(seconds: 5);
            continue;
          case 'expired' || 'denied':
            state = GitHubAccountState(
              phase: GitHubAccountPhase.signedOut,
              error: poll.status == 'expired' ? GitHubAccountError.expired : GitHubAccountError.denied,
            );
            return;
          case 'token':
            final token = poll.token!;
            final user = await github.user(token);
            if (!_live(attempt)) return;
            // Written before the state changes, so a sign-out that arrives
            // meanwhile deletes after this write rather than before it.
            await _inOrder(() async {
              try {
                await store.write(storageKey, jsonEncode({'token': token, 'id': user.id, 'login': user.login}));
              } on Object {
                // Still signed in for this run; the next start asks again.
              }
              if (!_live(attempt)) {
                try {
                  await store.delete(storageKey);
                } on Object {
                  // Restored next start; the person can sign out from there.
                }
              }
            });
            if (!_live(attempt)) return;
            state = GitHubAccountState(
              phase: GitHubAccountPhase.signedIn,
              id: user.id,
              login: user.login,
              credential: GitHubAccountCredential(token),
            );
            return;
        }
      }
    } on Object catch (error) {
      if (!_live(attempt)) return;
      final unconfigured = error is GitHubAuthException && error.unconfigured;
      state = GitHubAccountState(
        phase: GitHubAccountPhase.signedOut,
        error: unconfigured ? GitHubAccountError.unconfigured : GitHubAccountError.network,
      );
    }
  }

  /// Stops waiting for approval. A code already approved on GitHub just
  /// expires unused. A sheet closing as the app shuts down may call this late.
  void cancelSignIn() {
    if (!ref.mounted || state.phase == GitHubAccountPhase.restoring || state.phase == GitHubAccountPhase.signedIn) return;
    _attempt++;
    state = _signedOut;
  }

  /// Forgets the token on this phone. Throws, and stays signed in, when the
  /// stored copy cannot be deleted: it would come back on the next start.
  Future<void> signOut() async {
    _attempt++;
    final store = _store;
    await _inOrder(() => store.delete(storageKey));
    if (ref.mounted) state = _signedOut;
  }

  /// GitHub no longer accepts this token (revoked, or the App's access
  /// removed), so ask for a new sign-in.
  Future<void> markInvalid() async {
    if (state.phase != GitHubAccountPhase.signedIn) return;
    _attempt++;
    state = _signedOut;
    final store = _store;
    try {
      await _inOrder(() => store.delete(storageKey));
    } on Object {
      // The next start restores it, GitHub refuses it again, and it ends here.
    }
  }
}
