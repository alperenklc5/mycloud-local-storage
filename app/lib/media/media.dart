import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../api/client.dart';

enum MediaKind { none, image, video }

const _imageExts = {
  'jpg',
  'jpeg',
  'png',
  'gif',
  'webp',
  'heic',
  'heif',
  'bmp',
  'tif',
  'tiff',
};
const _videoExts = {'mp4', 'mov', 'mkv', 'webm', 'avi', 'm4v', '3gp'};

MediaKind mediaKindOf(String name) {
  final i = name.lastIndexOf('.');
  if (i < 0) return MediaKind.none;
  final ext = name.substring(i + 1).toLowerCase();
  if (_imageExts.contains(ext)) return MediaKind.image;
  if (_videoExts.contains(ext)) return MediaKind.video;
  return MediaKind.none;
}

/// Downloads server-made previews once and keeps them on disk, so scrolling
/// back through a folder (or reopening the app) costs no network.
/// At most [maxParallel] requests run at once; the rest wait in line,
/// newest first, so the tiles currently on screen load before old ones.
class ThumbCache {
  final ApiClient api;
  final Directory dir;
  final int maxParallel;

  final _inflight = <String, Future<File?>>{};
  final _waiting = <Completer<void>>[];
  final _unsupported = <String>{};
  int _running = 0;

  ThumbCache(this.api, this.dir, {this.maxParallel = 6});

  String _key(Entry e, bool preview) {
    final raw =
        '${api.cacheKey}|${e.path}|${e.size}|'
        '${e.modTime.millisecondsSinceEpoch}|${preview ? 'p' : 't'}';
    return sha1.convert(utf8.encode(raw)).toString();
  }

  /// Returns the preview file if it is already on disk, without waiting.
  File? cached(Entry e, {bool preview = false}) {
    final f = _file(_key(e, preview));
    return f.existsSync() ? f : null;
  }

  File _file(String key) =>
      File(p.join(dir.path, key.substring(0, 2), '$key.jpg'));

  /// Null means the server cannot make a preview for this file.
  Future<File?> get(Entry e, {bool preview = false}) {
    final key = _key(e, preview);
    if (_unsupported.contains(key)) return Future.value(null);
    final hit = cached(e, preview: preview);
    if (hit != null) return Future.value(hit);
    return _inflight[key] ??= _fetch(e, key, preview).whenComplete(() {
      // A block body on purpose: `=> _inflight.remove(key)` would return
      // this very future, and whenComplete would wait on itself forever.
      _inflight.remove(key);
    });
  }

  Future<File?> _fetch(Entry e, String key, bool preview) async {
    await _acquire();
    try {
      final f = _file(key);
      final status = await api.fetchToFile(
        api.thumbUri(e.path, preview: preview),
        f,
      );
      if (status == 200) return f;
      if (status == 415 || status == 422) {
        _unsupported.add(key);
        return null;
      }
      throw HttpException('thumbnail: HTTP $status');
    } finally {
      _release();
    }
  }

  Future<void> _acquire() async {
    if (_running < maxParallel) {
      _running++;
      return;
    }
    final c = Completer<void>();
    _waiting.add(c);
    await c.future; // _release hands its slot over directly
  }

  void _release() {
    if (_waiting.isNotEmpty) {
      _waiting.removeLast().complete(); // newest request first
    } else {
      _running--;
    }
  }
}
