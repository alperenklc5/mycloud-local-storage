import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../api/client.dart';
import 'transfer.dart';

/// Thrown inside a running job when the user paused or canceled it.
class _Stopped implements Exception {}

class _Job {
  final HttpClient http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(seconds: 30);
  TransferStatus? stopAs; // set when the user pauses/cancels
  int lastSampleBytes = 0;

  void stop(TransferStatus as) {
    stopAs = as;
    http.close(force: true);
  }

  void check() {
    if (stopAs != null) throw _Stopped();
  }
}

/// Aggregate numbers for the badge / panel header.
class TransferSummary {
  final int running, queued, paused, failed, done;
  final int totalBytes, transferredBytes;
  final double speed;

  const TransferSummary({
    this.running = 0,
    this.queued = 0,
    this.paused = 0,
    this.failed = 0,
    this.done = 0,
    this.totalBytes = 0,
    this.transferredBytes = 0,
    this.speed = 0,
  });

  int get active => running + queued + paused + failed;
  double get progress => totalBytes == 0 ? 0 : transferredBytes / totalBytes;
  Duration? get eta => speed < 1
      ? null
      : Duration(seconds: ((totalBytes - transferredBytes) / speed).ceil());
}

/// Queues uploads and downloads, runs a few at a time, retries on network
/// errors and resumes where it left off. The UI listens to this one object
/// instead of every upload firing its own notification.
class TransferManager extends ChangeNotifier {
  ApiClient api;
  final File? stateFile;
  int maxConcurrent;

  final List<Transfer> transfers = [];
  final Map<String, _Job> _jobs = {};
  final _completed = StreamController<Transfer>.broadcast();
  Timer? _ticker;
  bool _dirty = false;
  Timer? _saveDebounce;

  static const _maxAttempts = 6;
  static const _tick = Duration(milliseconds: 500);

  /// Folder for copies of picked files (Android hands out content:// URIs,
  /// not paths). Uploads from here are deleted once done or canceled.
  final Directory? tempDir;

  TransferManager(
    this.api, {
    this.stateFile,
    this.maxConcurrent = 3,
    this.tempDir,
  });

  /// Fires once for every transfer that finishes successfully.
  Stream<Transfer> get completed => _completed.stream;

  static Future<TransferManager> load(
    ApiClient api,
    File stateFile, {
    Directory? tempDir,
  }) async {
    final m = TransferManager(api, stateFile: stateFile, tempDir: tempDir);
    try {
      if (await stateFile.exists()) {
        final list = jsonDecode(await stateFile.readAsString()) as List;
        m.transfers.addAll(
          list.cast<Map<String, dynamic>>().map(Transfer.fromJson),
        );
      }
    } catch (e) {
      debugPrint('transfer state unreadable, starting empty: $e');
    }
    m._pump();
    return m;
  }

  // ---------------------------------------------------------------- queries

  List<Transfer> get active => transfers.where((t) => t.isActive).toList();

  List<Transfer> get finished => transfers
      .where((t) => t.status == TransferStatus.done)
      .toList()
      .reversed
      .toList();

  TransferSummary get summary {
    var running = 0, queued = 0, paused = 0, failed = 0, done = 0;
    var total = 0, transferred = 0;
    var speed = 0.0;
    for (final t in transfers) {
      switch (t.status) {
        case TransferStatus.running:
          running++;
          speed += t.speed;
        case TransferStatus.queued:
          queued++;
        case TransferStatus.paused:
          paused++;
        case TransferStatus.failed:
          failed++;
        case TransferStatus.done:
          done++;
        case TransferStatus.canceled:
          break;
      }
      if (t.isActive) {
        total += t.size;
        transferred += t.transferred;
      }
    }
    return TransferSummary(
      running: running,
      queued: queued,
      paused: paused,
      failed: failed,
      done: done,
      totalBytes: total,
      transferredBytes: transferred,
      speed: speed,
    );
  }

  // ---------------------------------------------------------------- actions

  /// Queues uploads into [remoteDir]. [names] optionally gives the name to
  /// store each file under (default: the local file name).
  Future<void> addUploads(
    List<String> localPaths,
    String remoteDir, {
    List<String>? names,
  }) async {
    for (var i = 0; i < localPaths.length; i++) {
      final path = localPaths[i];
      final f = File(path);
      if (!await f.exists()) continue;
      transfers.add(
        Transfer(
          id: _newId(),
          kind: TransferKind.upload,
          name: names?[i] ?? p.basename(path),
          localPath: path,
          remotePath: remoteDir,
          size: await f.length(),
        ),
      );
    }
    _changed();
  }

  void addDownload(Entry entry, String destDir) {
    transfers.add(
      Transfer(
        id: _newId(),
        kind: TransferKind.download,
        name: entry.name,
        localPath: p.join(destDir, entry.name),
        remotePath: entry.path,
        size: entry.size,
      ),
    );
    _changed();
  }

  void pause(String id) {
    final t = _find(id);
    if (t == null) return;
    if (t.status == TransferStatus.running) {
      _jobs[id]?.stop(TransferStatus.paused);
    } else if (t.status == TransferStatus.queued) {
      t.status = TransferStatus.paused;
      _changed();
    }
  }

  void resume(String id) {
    final t = _find(id);
    if (t == null) return;
    if (t.status == TransferStatus.paused ||
        t.status == TransferStatus.failed) {
      t.status = TransferStatus.queued;
      t.error = null;
      t.attempts = 0;
      _changed();
    }
  }

  void cancel(String id) {
    final t = _find(id);
    if (t == null) return;
    if (t.status == TransferStatus.running) {
      _jobs[id]?.stop(TransferStatus.canceled);
    } else if (t.isActive) {
      _finalizeCancel(t);
    }
  }

  void pauseAll() {
    for (final t in active) {
      pause(t.id);
    }
  }

  void resumeAll() {
    for (final t in active) {
      resume(t.id);
    }
  }

  void clearFinished() {
    transfers.removeWhere(
      (t) =>
          t.status == TransferStatus.done ||
          t.status == TransferStatus.canceled,
    );
    _changed();
  }

  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final j in _jobs.values) {
      j.stop(TransferStatus.queued);
    }
    _ticker?.cancel();
    _saveDebounce?.cancel();
    _save();
    _completed.close();
    super.dispose();
  }

  // -------------------------------------------------------------- scheduler

  void _changed() {
    if (_disposed) return;
    _scheduleSave();
    notifyListeners();
    _pump();
  }

  void _pump() {
    while (_jobs.length < maxConcurrent) {
      final next = transfers
          .where((t) => t.status == TransferStatus.queued)
          .firstOrNull;
      if (next == null) break;
      _start(next);
    }
    _ensureTicker();
  }

  void _ensureTicker() {
    if (_jobs.isEmpty) {
      _ticker?.cancel();
      _ticker = null;
      return;
    }
    _ticker ??= Timer.periodic(_tick, (_) => _onTick());
  }

  /// Samples speed and repaints at most twice a second, instead of on every
  /// network chunk.
  void _onTick() {
    final seconds = _tick.inMilliseconds / 1000;
    for (final entry in _jobs.entries) {
      final t = _find(entry.key);
      if (t == null) continue;
      final job = entry.value;
      final delta = max(0, t.transferred - job.lastSampleBytes);
      job.lastSampleBytes = t.transferred;
      final instant = delta / seconds;
      t.speed = t.speed == 0 ? instant : t.speed * 0.7 + instant * 0.3;
    }
    if (_dirty) {
      _dirty = false;
      notifyListeners();
    }
  }

  Future<void> _start(Transfer t) async {
    final job = _Job()..lastSampleBytes = t.transferred;
    _jobs[t.id] = job;
    t.status = TransferStatus.running;
    t.error = null;
    t.speed = 0;
    notifyListeners();

    try {
      if (t.kind == TransferKind.upload) {
        await _runUpload(t, job);
      } else {
        await _runDownload(t, job);
      }
      t.status = TransferStatus.done;
      t.transferred = t.size;
      t.finishedAt = DateTime.now();
      _dropTempCopy(t);
      if (!_completed.isClosed) _completed.add(t);
    } catch (e) {
      if (job.stopAs == TransferStatus.canceled) {
        _jobs.remove(t.id);
        _finalizeCancel(t);
        return;
      } else if (job.stopAs != null) {
        t.status = job.stopAs!;
      } else if (e is _Fatal) {
        t.status = TransferStatus.failed;
        t.error = e.message;
      } else {
        t.attempts++;
        t.error = _describe(e);
        // Maybe we left home: look for the server on another address.
        unawaited(api.reselect());
        if (t.attempts < _maxAttempts) {
          // Network hiccup: wait a bit, then go back to the queue.
          t.status = TransferStatus.paused;
          final wait = Duration(seconds: min(30, 1 << t.attempts));
          Timer(wait, () {
            if (t.status == TransferStatus.paused && t.error != null) {
              t.status = TransferStatus.queued;
              _changed();
            }
          });
        } else {
          t.status = TransferStatus.failed;
        }
      }
    } finally {
      t.speed = 0;
      _jobs.remove(t.id);
      job.http.close(force: true);
    }
    _changed();
  }

  /// Deletes the cache copy behind an upload, if it is one.
  void _dropTempCopy(Transfer t) {
    final dir = tempDir;
    if (dir == null || t.kind != TransferKind.upload) return;
    if (p.isWithin(dir.path, t.localPath)) {
      File(t.localPath).delete().then((_) {}, onError: (_) {});
    }
  }

  void _finalizeCancel(Transfer t) {
    t.status = TransferStatus.canceled;
    _dropTempCopy(t);
    if (t.kind == TransferKind.upload && t.uploadUrl != null) {
      _deleteUpload(t.uploadUrl!); // free the partial file on the server
    } else if (t.kind == TransferKind.download) {
      File('${t.localPath}.part').delete().then((_) {}, onError: (_) {});
    }
    transfers.remove(t);
    _changed();
  }

  // ------------------------------------------------------------ upload (tus)

  Future<void> _runUpload(Transfer t, _Job job) async {
    final file = File(t.localPath);
    if (!await file.exists()) throw _Fatal('Yerel dosya bulunamadı');
    t.size = await file.length();

    var offset = -1;
    if (t.uploadUrl != null) {
      offset = await _tusOffset(job, t.uploadUrl!);
      job.check();
    }
    if (offset < 0) {
      t.uploadUrl = await _tusCreate(job, t);
      offset = 0;
      _scheduleSave();
    }
    t.transferred = offset;
    job.lastSampleBytes = offset;

    while (offset < t.size) {
      job.check();
      offset = await _tusPatch(job, t, file, offset);
    }
  }

  Future<String> _tusCreate(_Job job, Transfer t) async {
    String b64(String s) => base64.encode(utf8.encode(s));
    final req = await job.http.postUrl(api.uri('api/uploads'));
    api.authHeaders.forEach(req.headers.set);
    req.headers
      ..set('Tus-Resumable', '1.0.0')
      ..set('Upload-Length', '${t.size}')
      ..set(
        'Upload-Metadata',
        'filename ${b64(t.name)},dir ${b64(t.remotePath)}',
      );
    final resp = await req.close();
    await resp.drain<void>();
    if (resp.statusCode == 401) throw _Fatal('Yetkisiz: token hatalı');
    if (resp.statusCode == 413) throw _Fatal('Dosya sunucu sınırından büyük');
    if (resp.statusCode != 201) {
      throw HttpException('create failed: ${resp.statusCode}');
    }
    final loc = resp.headers.value('location');
    if (loc == null) throw HttpException('no Location header');
    // Keep only the path: the same upload can be resumed over another
    // address of the server (home network or Tailscale).
    return Uri.parse(loc).path;
  }

  /// Bytes the server already has, or -1 if the upload no longer exists.
  Future<int> _tusOffset(_Job job, String url) async {
    final req = await job.http.headUrl(_uploadUri(url));
    api.authHeaders.forEach(req.headers.set);
    req.headers.set('Tus-Resumable', '1.0.0');
    final resp = await req.close();
    await resp.drain<void>();
    if (resp.statusCode == 404 || resp.statusCode == 410) return -1;
    if (resp.statusCode != 200) {
      throw HttpException('HEAD failed: ${resp.statusCode}');
    }
    return int.parse(resp.headers.value('upload-offset') ?? '0');
  }

  Future<int> _tusPatch(_Job job, Transfer t, File file, int offset) async {
    final req = await job.http.openUrl('PATCH', _uploadUri(t.uploadUrl!));
    api.authHeaders.forEach(req.headers.set);
    req.headers
      ..set('Tus-Resumable', '1.0.0')
      ..set('Upload-Offset', '$offset')
      ..set('Content-Type', 'application/offset+octet-stream');
    req.contentLength = t.size - offset;

    var sent = offset;
    await req.addStream(
      file.openRead(offset).map((chunk) {
        sent += chunk.length;
        t.transferred = sent;
        _dirty = true;
        return chunk;
      }),
    );
    final resp = await req.close();
    await resp.drain<void>();

    if (resp.statusCode == 409) {
      // Server and client disagree on the offset: ask the server.
      final server = await _tusOffset(job, t.uploadUrl!);
      if (server < 0) {
        t.uploadUrl = null;
        throw HttpException('upload expired on server');
      }
      return server;
    }
    if (resp.statusCode == 404) {
      t.uploadUrl = null; // start over with a new upload next attempt
      throw HttpException('upload expired on server');
    }
    if (resp.statusCode != 204) {
      throw HttpException('PATCH failed: ${resp.statusCode}');
    }
    return int.parse(resp.headers.value('upload-offset') ?? '$sent');
  }

  /// Upload URL on the address in use now. Older entries stored a full URL;
  /// only their path is used.
  Uri _uploadUri(String stored) => api.baseUrl.resolve(Uri.parse(stored).path);

  void _deleteUpload(String url) async {
    final http = HttpClient();
    try {
      final req = await http.deleteUrl(_uploadUri(url));
      api.authHeaders.forEach(req.headers.set);
      req.headers.set('Tus-Resumable', '1.0.0');
      await (await req.close()).drain<void>();
    } catch (_) {
      // Best effort: the server also cleans up stale uploads itself.
    } finally {
      http.close();
    }
  }

  // --------------------------------------------------------------- download

  Future<void> _runDownload(Transfer t, _Job job) async {
    final part = File('${t.localPath}.part');
    await part.parent.create(recursive: true);
    var have = await part.exists() ? await part.length() : 0;

    final req = await job.http.getUrl(api.downloadUri(t.remotePath));
    api.authHeaders.forEach(req.headers.set);
    if (have > 0) req.headers.set('Range', 'bytes=$have-');
    final resp = await req.close();

    if (resp.statusCode == 404) throw _Fatal('Dosya sunucuda bulunamadı');
    if (resp.statusCode == 416) {
      // We already have every byte.
      await resp.drain<void>();
    } else {
      if (resp.statusCode == 200) {
        have = 0; // server ignored the range: start over
        t.size = resp.contentLength >= 0 ? resp.contentLength : t.size;
      } else if (resp.statusCode != 206) {
        throw HttpException('download failed: ${resp.statusCode}');
      }
      t.transferred = have;
      job.lastSampleBytes = have;
      final sink = part.openWrite(
        mode: have == 0 ? FileMode.write : FileMode.append,
      );
      try {
        await for (final chunk in resp) {
          job.check();
          sink.add(chunk);
          t.transferred += chunk.length;
          _dirty = true;
        }
      } finally {
        await sink.close();
      }
    }

    final target = await _uniqueFile(t.localPath);
    await part.rename(target);
    t.localPath = target;
  }

  Future<String> _uniqueFile(String path) async {
    if (!await File(path).exists()) return path;
    final dir = p.dirname(path);
    final ext = p.extension(path);
    final base = p.basenameWithoutExtension(path);
    for (var i = 1; ; i++) {
      final candidate = p.join(dir, '$base ($i)$ext');
      if (!await File(candidate).exists()) return candidate;
    }
  }

  // ---------------------------------------------------------------- helpers

  Transfer? _find(String id) => transfers.where((t) => t.id == id).firstOrNull;

  void _scheduleSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 300), _save);
  }

  Future<void> _save() async {
    final f = stateFile;
    if (f == null) return;
    try {
      await f.parent.create(recursive: true);
      final keep = transfers.where((t) => t.status != TransferStatus.canceled);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(keep.map((t) => t.toJson()).toList()));
      await tmp.rename(f.path);
    } catch (e) {
      debugPrint('could not save transfers: $e');
    }
  }

  static int _seq = 0;
  static String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${_seq++}';

  static String _describe(Object e) => switch (e) {
    SocketException() => 'Bağlantı koptu, tekrar denenecek',
    HttpException(:final message) => message,
    _ => e.toString(),
  };
}

/// An error that retrying will not fix.
class _Fatal implements Exception {
  final String message;
  _Fatal(this.message);
}
