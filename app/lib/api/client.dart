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
class ApiClient {
  final Uri baseUrl;
  final String token;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8);

  ApiClient(String base, this.token)
    : baseUrl = Uri.parse(base.endsWith('/') ? base : '$base/');

  Map<String, String> get authHeaders =>
      token.isEmpty ? {} : {'Authorization': 'Bearer $token'};

  Uri uri(String path, [Map<String, String>? query]) =>
      baseUrl.resolve(path).replace(queryParameters: query);

  Future<void> health() async {
    await _send('GET', 'api/health');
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
    final req = await _http.getUrl(url);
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

  Future<String> _send(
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
