import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

typedef ExternalLinkOpener = Future<bool> Function(Uri url);

/// Opens a web link in the system browser; false when no browser accepts it.
final externalLinkOpenerProvider = Provider<ExternalLinkOpener>(
  (ref) => (url) => launchUrl(url, mode: LaunchMode.externalApplication),
);
