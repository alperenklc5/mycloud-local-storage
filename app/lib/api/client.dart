import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// One file or folder as returned by GET /api/files.
class Entry {
  final String name;
  final String path;
  final bool isDir;
  final int size;
  final DateTime modTime;

  /// Hidden entries have a name starting with "." on the server.
  final bool hidden;

  Entry({
    required this.name,
    required this.path,
    required this.isDir,
    required this.size,
    required this.modTime,
    this.hidden = false,
  });

  /// Name shown to the user (without the leading "." of hidden entries).
  String get displayName =>
      hidden && name.startsWith('.') ? name.substring(1) : name;

  /// Folder that contains this entry.
  String get parent {
    final i = path.lastIndexOf('/');
    return i <= 0 ? '/' : path.substring(0, i);
  }

  factory Entry.fromJson(Map<String, dynamic> j) => Entry(
    name: j['name'] as String,
    path: j['path'] as String,
    isDir: j['isDir'] as bool,
    size: (j['size'] as num).toInt(),
    modTime: DateTime.parse(j['modTime'] as String).toLocal(),
    hidden: j['hidden'] as bool? ?? false,
  );
}

class ApiException implements Exception {
  final int status;
  final String message;
  ApiException(this.status, this.message);

  @override
  String toString() => switch (status) {
    401 => 'Yetkisiz: token hatalı',
    404 => 'Bulunamadı',
    400 => 'Geçersiz işlem (ör. klasör kendi içine taşınamaz)',
    409 => 'Bu isimde bir öğe zaten var',
    0 => 'Sunucuya ulaşılamadı: $message',
    _ => 'Sunucu hatası ($status): $message',
  };
}

/// Thin wrapper around the MyCloud v2 HTTP API.
///
/// A server can have several addresses (home network, Tailscale). The
/// client uses the best one that answers and moves to another when a
/// request cannot reach the server.
class ApiClient {
  /// Addresses of this server, best first (home network, then Tailscale).
  List<Uri> candidates;

  /// The address in use right now.
  Uri baseUrl;

  final String token;

  /// Random id the server reports in /api/health (no token needed). An
  /// address is used only if it reports this id, so the token is never sent
  /// to some other device that has the same address on another network.
  String? serverId;

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8);
  Future<bool>? _reselecting;

  ApiClient(
    String base,
    this.token, {
    List<String> alternatives = const [],
    this.serverId,
  }) : candidates = _dedupe([base, ...alternatives]),
       baseUrl = _norm(base);

  static Uri _norm(String s) => Uri.parse(s.endsWith('/') ? s : '$s/');

  static List<Uri> _dedupe(Iterable<String> urls) {
    final seen = <String>{};
    return [
      for (final u in urls.map(_norm))
        if (seen.add(u.toString())) u,
    ];
  }

  /// Replaces the known addresses, keeping the current one if listed.
  void setCandidates(List<String> urls) {
    if (urls.isEmpty) return;
    candidates = _dedupe(urls);
    if (!candidates.contains(baseUrl)) baseUrl = candidates.first;
  }

  /// Orders addresses: home network first (fastest), then Tailscale
  /// (100.64.0.0/10), then anything else. Keeps the order within a group.
  static List<String> orderUrls(Iterable<String> urls) {
    int rank(String u) {
      final host = Uri.tryParse(u)?.host ?? '';
      final p = host.split('.').map(int.tryParse).toList();
      if (p.length != 4 || p.contains(null)) return 2;
      final (a, b) = (p[0]!, p[1]!);
      if (a == 192 && b == 168 || a == 10 || a == 172 && b >= 16 && b < 32) {
        return 0;
      }
      if (a == 100 && b >= 64 && b < 128) return 1;
      return 2;
    }

    final list = _dedupe(urls).map((u) => u.toString()).toList();
    final ranked = [for (var i = 0; i < list.length; i++) (rank(list[i]), i)];
    ranked.sort((x, y) => x.$1 != y.$1 ? x.$1 - y.$1 : x.$2 - y.$2);
    return [for (final r in ranked) list[r.$2]];
  }

  /// "Ev ağı" / "Tailscale" / the host, for showing the connection.
  String get connectionLabel {
    final host = baseUrl.host;
    final p = host.split('.').map(int.tryParse).toList();
    if (p.length == 4 && !p.contains(null)) {
      final (a, b) = (p[0]!, p[1]!);
      if (a == 100 && b >= 64 && b < 128) return 'Tailscale ($host)';
      if (a == 192 && b == 168 || a == 10 || a == 172 && b >= 16 && b < 32) {
        return 'Ev ağı ($host)';
      }
    }
    return host;
  }

  /// Key that stays the same for this server whatever address is used.
  String get cacheKey => serverId ?? token;

  Map<String, String> get authHeaders =>
      token.isEmpty ? {} : {'Authorization': 'Bearer $token'};

  Uri uri(String path, [Map<String, String>? query]) =>
      baseUrl.resolve(path).replace(queryParameters: query);

  /// The id [base] reports, or null if it does not answer in time.
  /// Sends no token.
  static Future<String?> probe(
    Uri base, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final c = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await c.getUrl(base.resolve('api/health')).timeout(timeout);
      final resp = await req.close().timeout(timeout);
      final body = await utf8.decodeStream(resp).timeout(timeout);
      if (resp.statusCode != 200) return null;
      final j = jsonDecode(body);
      if (j is! Map || j['ok'] != true) return null;
      return j['id'] as String? ?? '';
    } catch (_) {
      return null;
    } finally {
      c.close(force: true);
    }
  }

  /// Switches to the best address that answers as this server.
  /// Returns false when none does (offline, or server down).
  Future<bool> reselect() => _reselecting ??= _reselect().whenComplete(() {
    _reselecting = null; // block body: do not return the future itself
  });

  Future<bool> _reselect() async {
    final ids = await Future.wait(candidates.map((c) => probe(c)));
    for (var i = 0; i < candidates.length; i++) {
      final id = ids[i];
      if (id == null) continue;
      final known = serverId;
      if (known != null && known.isNotEmpty && id != known) continue;
      if (known == null || known.isEmpty) serverId = id;
      baseUrl = candidates[i];
      return true;
    }
    return false;
  }

  /// Checks the server is up; returns its id.
  Future<String> health() async {
    final body = await _send('GET', 'api/health');
    final id = jsonDecode(body)['id'] as String? ?? '';
    if (serverId == null || serverId!.isEmpty) serverId = id;
    return id;
  }

  /// All addresses the server says it can be reached at.
  Future<List<String>> serverUrls() async {
    final body = await _send('GET', 'api/info');
    return (jsonDecode(body)['urls'] as List).cast<String>();
  }

  Future<List<Entry>> list(String path, {bool hidden = false}) async {
    final body = await _send(
      'GET',
      'api/files',
      query: {'path': path, if (hidden) 'hidden': '1'},
    );
    final entries = (jsonDecode(body)['entries'] as List)
        .cast<Map<String, dynamic>>()
        .map(Entry.fromJson)
        .toList();
    return entries;
  }

  Future<void> mkdir(String path) =>
      _send('POST', 'api/folders', json: {'path': path});

  Future<void> delete(String path) =>
      _send('DELETE', 'api/files', query: {'path': path});

  Future<void> move(String from, String to) =>
      _send('POST', 'api/files/move', json: {'from': from, 'to': to});

  /// Every file path under [path] (recursive), for backup dedupe.
  Future<List<String>> tree(String path) async {
    final body = await _send('GET', 'api/files/tree', query: {'path': path});
    return (jsonDecode(body)['files'] as List)
        .map((f) => (f as Map<String, dynamic>)['path'] as String)
        .toList();
  }

  /// Copies a file or folder into [toDir]; returns the new path.
  Future<String> copy(String from, String toDir) async {
    final body = await _send(
      'POST',
      'api/files/copy',
      json: {'from': from, 'toDir': toDir},
    );
    return jsonDecode(body)['path'] as String;
  }

  /// Hides or shows an entry; returns its new path.
  Future<String> setHidden(String path, bool hidden) async {
    final body = await _send(
      'POST',
      'api/files/hide',
      json: {'path': path, 'hidden': hidden},
    );
    return jsonDecode(body)['path'] as String;
  }

  Uri downloadUri(String path, {bool inline = false}) =>
      uri('api/download', {'path': path, if (inline) 'inline': '1'});

  Uri thumbUri(String path, {bool preview = false}) =>
      uri('api/thumb', {'path': path, if (preview) 'size': 'preview'});

  /// Downloads a URL into [dest] (with auth). Returns the HTTP status.
  Future<int> fetchToFile(Uri url, File dest) async {
    final HttpClientRequest req;
    try {
      req = await _http.getUrl(url);
    } on SocketException {
      unawaited(reselect()); // next attempt may use another address
      rethrow;
    }
    authHeaders.forEach(req.headers.set);
    final resp = await req.close();
    if (resp.statusCode != 200) {
      await resp.drain<void>();
      return resp.statusCode;
    }
    final tmp = File('${dest.path}.tmp');
    await tmp.parent.create(recursive: true);
    final sink = tmp.openWrite();
    try {
      await resp.pipe(sink);
    } catch (_) {
      await tmp.delete().then((_) {}, onError: (_) {});
      rethrow;
    }
    await tmp.rename(dest.path);
    return 200;
  }

  /// Sends a request; when the server cannot be reached, looks for another
  /// working address and tries once more.
  Future<String> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? json,
  }) async {
    try {
      return await _sendOnce(method, path, query: query, json: json);
    } on ApiException catch (e) {
      if (e.status != 0 || !await reselect()) rethrow;
      return _sendOnce(method, path, query: query, json: json);
    }
  }

  Future<String> _sendOnce(
    String method,
    String path, {
    Map<String, String>? query,
    Object? json,
  }) async {
    try {
      final req = await _http.openUrl(method, uri(path, query));
      authHeaders.forEach(req.headers.set);
      if (json != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(json));
      }
      final resp = await req.close();
      final body = await utf8.decodeStream(resp);
      if (resp.statusCode >= 400) {
        String msg = body;
        try {
          msg = jsonDecode(body)['error'] as String;
        } catch (_) {}
        throw ApiException(resp.statusCode, msg);
      }
      return body;
    } on SocketException catch (e) {
      throw ApiException(0, e.message);
    } on HttpException catch (e) {
      throw ApiException(0, e.message);
    }
  }

  void close() => _http.close(force: true);
}
