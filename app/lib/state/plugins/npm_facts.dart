// npm registry metadata for market integrity checks: `dist.integrity` proves
// the registry serves the pinned version the market checked.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// What the registry says about one npm version.
class NpmFacts {
  const NpmFacts({this.integrity});

  /// `dist.integrity` (`sha512-…`).
  final String? integrity;
}

class HttpNpmFacts {
  HttpNpmFacts({HttpClient Function()? client}) : _client = client ?? HttpClient.new;

  final HttpClient Function() _client;

  /// The public registry first, then the npmmirror copy (same tarballs, same
  /// integrity), which answers where the first one is slow.
  static const registries = ['https://registry.npmjs.org', 'https://registry.npmmirror.com'];

  Future<NpmFacts?> fetch(String name, String version) async {
    final path = '${Uri.encodeComponent(name).replaceAll('%40', '@')}/${Uri.encodeComponent(version)}';
    for (final registry in registries) {
      try {
        final json = await _getJson(Uri.parse('$registry/$path'), timeout: const Duration(seconds: 6));
        if (json is! Map) continue;
        final dist = json['dist'];
        return NpmFacts(integrity: dist is Map && dist['integrity'] is String ? dist['integrity'] as String : null);
      } catch (_) {
        continue;
      }
    }
    return null;
  }

  Future<Object?> _getJson(Uri url, {required Duration timeout}) async {
    final http = _client()
      ..connectionTimeout = timeout
      ..userAgent = 'dsh-app';
    try {
      final request = await http.getUrl(url);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw HttpException('HTTP ${response.statusCode}', uri: url);
      }
      final body = await response.transform(utf8.decoder).join().timeout(timeout);
      if (body.length > 2 * 1024 * 1024) throw const HttpException('response too large');
      return jsonDecode(body);
    } finally {
      http.close(force: true);
    }
  }
}

final npmFactsProvider = Provider<HttpNpmFacts>((ref) => HttpNpmFacts());
