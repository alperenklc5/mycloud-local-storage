/// Decides which phone photos/videos still need backing up.
///
/// Phone files are mirrored under a server root using their folder on the
/// phone, e.g. `DCIM/Camera/IMG_1.jpg` → `/Telefon_Yedekleri/DCIM/Camera/IMG_1.jpg`.
/// That is the layout the old app used, so files it already uploaded are
/// recognised and not sent again.
library;

class LocalMedia {
  final String id;

  /// Folder on the phone relative to its storage root, e.g. "DCIM/Camera/".
  final String relativeDir;
  final String name;

  const LocalMedia({
    required this.id,
    required this.relativeDir,
    required this.name,
  });
}

class PlannedUpload {
  final LocalMedia media;

  /// Server folder the file goes into.
  final String remoteDir;

  const PlannedUpload(this.media, this.remoteDir);

  String get remotePath => '$remoteDir/${media.name}';
}

String _cleanDir(String dir) => dir
    .replaceAll('\\', '/')
    .split('/')
    .where((s) => s.isNotEmpty && s != '.' && s != '..')
    .join('/');

/// The server folder for a phone folder.
String remoteDirFor(String root, String relativeDir) {
  final r = _cleanDir(root);
  final d = _cleanDir(relativeDir);
  final joined = [r, d].where((s) => s.isNotEmpty).join('/');
  return '/$joined';
}

/// Comparison key for a server path. Hiding something on the server puts a
/// "." in front of its name (or a parent folder's name); those still count
/// as backed up, so leading dots are ignored here.
String backupKey(String path) => path
    .split('/')
    .where((s) => s.isNotEmpty)
    .map((s) => s.replaceFirst(RegExp(r'^\.+'), ''))
    .join('/');

/// Returns the phone files missing on the server, in the given order.
///
/// [serverPaths] are full server paths under the backup root.
/// [alreadyQueued] are server paths already waiting in the transfer queue.
List<PlannedUpload> planBackup({
  required String root,
  required Iterable<LocalMedia> local,
  required Iterable<String> serverPaths,
  Iterable<String> alreadyQueued = const [],
}) {
  final have = <String>{
    for (final p in serverPaths) backupKey(p),
    for (final p in alreadyQueued) backupKey(p),
  };
  final out = <PlannedUpload>[];
  for (final m in local) {
    if (m.name.isEmpty || m.name.startsWith('.')) continue; // trash etc.
    final dir = remoteDirFor(root, m.relativeDir);
    final key = backupKey('$dir/${m.name}');
    if (have.add(key)) out.add(PlannedUpload(m, dir));
  }
  return out;
}
