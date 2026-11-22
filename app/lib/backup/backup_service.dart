import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/client.dart';
import '../transfers/transfer.dart';
import '../transfers/transfer_manager.dart';
import 'planner.dart';

/// Backs up the phone's photos and videos to the server.
///
/// A run reads the gallery, asks the server which files it already has
/// (one request), and queues only the missing ones in the normal transfer
/// queue, so progress, pausing and resuming work like any other upload.
/// It runs when the app opens or comes back to the foreground; uploads
/// continue while the app is open and resume next time if interrupted.
class BackupService extends ChangeNotifier {
  final ApiClient api;
  final TransferManager tm;
  final SharedPreferences prefs;

  BackupService(this.api, this.tm, this.prefs);

  static const _kEnabled = 'backup.enabled';
  static const _kRoot = 'backup.root';
  static const _kVideos = 'backup.videos';
  static const _kExcluded = 'backup.excludedAlbums';
  static const _kLastRun = 'backup.lastRun';
  static const _kLastQueued = 'backup.lastQueued';

  /// Same folder the old app used, so existing backups are recognised.
  static const defaultRoot = '/Telefon_Yedekleri';
  static const _minInterval = Duration(minutes: 15);

  bool get enabled => prefs.getBool(_kEnabled) ?? false;
  String get root => prefs.getString(_kRoot) ?? defaultRoot;
  bool get videos => prefs.getBool(_kVideos) ?? true;

  /// Albums the user switched off. New albums are included automatically.
  Set<String> get excludedAlbums =>
      (prefs.getStringList(_kExcluded) ?? const []).toSet();

  DateTime? get lastRun {
    final ms = prefs.getInt(_kLastRun);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  int get lastQueued => prefs.getInt(_kLastQueued) ?? 0;

  bool running = false;
  String? status; // shown on the backup screen
  String? error;

  Future<void> setEnabled(bool v) async {
    await prefs.setBool(_kEnabled, v);
    notifyListeners();
    if (v) unawaited(run());
  }

  Future<void> setRoot(String v) async {
    await prefs.setString(_kRoot, v.trim().isEmpty ? defaultRoot : v.trim());
    notifyListeners();
  }

  Future<void> setVideos(bool v) async {
    await prefs.setBool(_kVideos, v);
    notifyListeners();
  }

  Future<void> setAlbumIncluded(String id, bool included) async {
    final ex = excludedAlbums;
    included ? ex.remove(id) : ex.add(id);
    await prefs.setStringList(_kExcluded, ex.toList());
    notifyListeners();
  }

  RequestType get _type => videos ? RequestType.common : RequestType.image;

  /// Asks for gallery access. Full access is needed; with "selected photos
  /// only" the backup would silently miss everything else.
  Future<bool> ensurePermission() async {
    final state = await PhotoManager.requestPermissionExtend(
      requestOption: const PermissionRequestOption(
        androidPermission: AndroidPermission(
          type: RequestType.common,
          // Keep GPS data in the uploaded originals.
          mediaLocation: true,
        ),
      ),
    );
    if (state == PermissionState.authorized) return true;
    error = state == PermissionState.limited
        ? 'Galeriye sadece seçili fotoğraflar için izin verildi. '
              'Yedekleme için "Tümüne izin ver" gerekli.'
        : 'Galeri izni verilmedi.';
    notifyListeners();
    return false;
  }

  Future<void> openSettings() => PhotoManager.openSetting();

  /// Albums (phone folders) with photos/videos, largest first.
  Future<List<(AssetPathEntity, int)>> albums() async {
    final paths = await PhotoManager.getAssetPathList(
      type: _type,
      hasAll: false,
    );
    final out = <(AssetPathEntity, int)>[];
    for (final p in paths) {
      out.add((p, await p.assetCountAsync));
    }
    out.sort((a, b) => b.$2.compareTo(a.$2));
    return out;
  }

  /// Runs a backup if it is on and the last one is not too recent.
  void maybeRun() {
    if (!enabled || running) return;
    final last = lastRun;
    if (last != null && DateTime.now().difference(last) < _minInterval) return;
    unawaited(run());
  }

  Future<void> run() async {
    if (running) return;
    running = true;
    error = null;
    status = 'Galeri taranıyor…';
    notifyListeners();
    try {
      if (!await ensurePermission()) return;

      // 1. Everything on the phone, in the chosen albums.
      final excluded = excludedAlbums;
      final assets = <String, AssetEntity>{};
      final local = <LocalMedia>[];
      for (final (album, count) in await albums()) {
        if (excluded.contains(album.id)) continue;
        for (var page = 0; page * 200 < count; page++) {
          final batch = await album.getAssetListPaged(page: page, size: 200);
          for (final a in batch) {
            if (a.type != AssetType.image && a.type != AssetType.video) {
              continue;
            }
            final name = a.title ?? await a.titleAsync;
            assets[a.id] = a;
            local.add(
              LocalMedia(
                id: a.id,
                relativeDir: a.relativePath ?? '',
                name: name,
              ),
            );
          }
        }
        status = 'Galeri taranıyor… (${local.length} dosya)';
        notifyListeners();
      }

      // 2. What the server already has, and what is already queued.
      status = 'Sunucudaki yedekler kontrol ediliyor…';
      notifyListeners();
      final server = await api.tree(root);
      final queued = tm.transfers
          .where(
            (t) =>
                t.kind == TransferKind.upload &&
                t.status != TransferStatus.canceled,
          )
          .map((t) => '${t.remotePath}/${t.name}');
      final plan = planBackup(
        root: root,
        local: local,
        serverPaths: server,
        alreadyQueued: queued,
      );

      // 3. Queue the new ones, grouped by folder.
      final byDir = <String, List<(String, String)>>{};
      for (final p in plan) {
        final file = await assets[p.media.id]!.originFile;
        if (file == null) continue;
        byDir.putIfAbsent(p.remoteDir, () => []).add((file.path, p.media.name));
      }
      var queuedNow = 0;
      for (final MapEntry(key: dir, value: files) in byDir.entries) {
        await tm.addUploads(
          [for (final f in files) f.$1],
          dir,
          names: [for (final f in files) f.$2],
        );
        queuedNow += files.length;
      }

      await prefs.setInt(_kLastRun, DateTime.now().millisecondsSinceEpoch);
      await prefs.setInt(_kLastQueued, queuedNow);
      status = queuedNow == 0
          ? 'Her şey yedekli (${local.length} dosya kontrol edildi)'
          : '$queuedNow yeni dosya yükleme kuyruğuna eklendi';
    } catch (e) {
      error = 'Yedekleme başarısız: $e';
      status = null;
    } finally {
      running = false;
      notifyListeners();
    }
  }
}
