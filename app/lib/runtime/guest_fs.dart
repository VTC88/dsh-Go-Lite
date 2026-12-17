// The on-device engine's Linux files, read and written from the app for what
// DSH has no remote method for (user skills and the user's AGENTS.md). The
// guest root is the rootfs under the app's files dir
// (RuntimeInstaller.kt: `filesDir/runtime/rootfs`); DSH home is `/root/.dsh`.
// The files are small; IO is synchronous.

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'local_paths.dart';

/// One user skill found on disk.
class LocalSkill {
  const LocalSkill({required this.name, required this.files, this.description});

  final String name;

  /// Relative path inside the skill folder → text.
  final Map<String, String> files;

  /// `description` from the front matter.
  final String? description;
}

class GuestFs {
  GuestFs(this.root);

  /// The rootfs directory (guest `/`).
  final Directory root;

  /// Guest DSH home.
  static const dshHome = '/root/.dsh';

  /// Guest shared agents home (`$DSH_AGENTS_HOME` default).
  static const agentsHome = '/root/.agents';

  /// Where imported skills go.
  static const skillsRoot = '$dshHome/skills';

  /// Where an imported AGENTS.md goes: the shared agents root, loaded after
  /// DSH home's (app-managed) one.
  static const importedAgentsMd = '$agentsHome/AGENTS.md';

  static const maxAgentsMdChars = 64 * 1024;

  /// The on-device rootfs; null when the runtime isn't installed.
  static Future<GuestFs?> local() async {
    try {
      final dir = Directory(LocalPaths.root ?? '${(await getApplicationSupportDirectory()).path}/runtime/rootfs');
      return dir.existsSync() ? GuestFs(dir) : null;
    } catch (_) {
      return null;
    }
  }

  File file(String guestPath) => File('${root.path}/${guestPath.replaceFirst(RegExp(r'^/+'), '')}');

  Directory dir(String guestPath) => Directory('${root.path}/${guestPath.replaceFirst(RegExp(r'^/+'), '')}');

  /// The text an import would replace (null: the file doesn't exist).
  Future<String?> readImportedAgentsMd() async {
    final f = file(importedAgentsMd);
    try {
      return f.existsSync() ? f.readAsStringSync() : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> deleteImportedAgentsMd() async {
    final f = file(importedAgentsMd);
    if (f.existsSync()) f.deleteSync();
  }

  Future<void> writeImportedAgentsMd(String text) async {
    final f = file(importedAgentsMd);
    f.parent.createSync(recursive: true);
    final tmp = File('${f.path}.dsh-app-tmp');
    tmp.writeAsStringSync(text, flush: true);
    tmp.renameSync(f.path);
  }
}

/// The on-device rootfs (null before the runtime is installed). Tests
/// override it with a temp directory.
final guestFsProvider = FutureProvider<GuestFs?>((ref) => GuestFs.local());
