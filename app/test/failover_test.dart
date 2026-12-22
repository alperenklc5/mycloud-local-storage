// Runs the real Go server (../server) and checks switching between
// addresses (home network <-> Tailscale) with the server-id check.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mycloud/api/client.dart';
import 'package:mycloud/transfers/transfer.dart';
import 'package:mycloud/transfers/transfer_manager.dart';

late Process server;
late Directory tmp;
const port = 18183;
const token = 't';
// Two addresses of the same server, like 192.168.x and 100.x.
const a = 'http://127.0.0.1:$port';
const b = 'http://localhost:$port';
const dead = 'http://127.0.0.1:1'; // nothing listens here

Future<void> waitFor(bool Function() cond) async {
  final end = DateTime.now().add(const Duration(seconds: 30));
  while (!cond()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  setUpAll(() async {
    tmp = await Directory.systemTemp.createTemp('mycloud_failover');
    final bin = '${tmp.path}/mycloud';
    final build = await Process.run('go', [
      'build',
      '-o',
      bin,
      '.',
    ], workingDirectory: '../server');
    if (build.exitCode != 0) fail('go build failed: ${build.stderr}');
    server = await Process.start(
      bin,
      [],
      environment: {
        'MYCLOUD_ADDR': ':$port',
        'MYCLOUD_DATA': '${tmp.path}/data',
        'MYCLOUD_TOKEN': token,
        'MYCLOUD_PREWARM': '0',
      },
    );
    for (var i = 0; i < 100; i++) {
      if (await ApiClient.probe(Uri.parse('$a/')) != null) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    fail('server did not start');
  });

  tearDownAll(() async {
    server.kill();
    await tmp.delete(recursive: true);
  });

  test('picks the first address that answers', () async {
    final api = ApiClient(dead, token, alternatives: [a]);
    expect(await api.reselect(), isTrue);
    expect(api.baseUrl.toString(), '$a/');
    expect(api.serverId, isNotEmpty);
    api.close();
  });

  test(
    'a request on a dead address moves to a working one by itself',
    () async {
      final api = ApiClient(dead, token, alternatives: [a]);
      expect(await api.list('/'), isA<List<Entry>>());
      expect(api.baseUrl.toString(), '$a/');
      api.close();
    },
  );

  test('an address answering as another server is not used', () async {
    // Like 192.168.1.50 in a café being some other device.
    final api = ApiClient(a, token, serverId: 'baska-bir-sunucu');
    expect(await api.reselect(), isFalse);
    api.close();
  });

  test('the server reports its addresses', () async {
    final api = ApiClient(a, token);
    final urls = await api.serverUrls();
    expect(urls, everyElement(endsWith(':$port')));
    api.close();
  });

  test('an upload paused on one address finishes on another', () async {
    final api = ApiClient(a, token, alternatives: [b]);
    await api.reselect();
    final tm = TransferManager(api);
    final rnd = Random(1);
    final src = File('${tmp.path}/buyuk.bin')
      ..writeAsBytesSync(List.generate(32 << 20, (_) => rnd.nextInt(256)));
    await tm.addUploads([src.path], '/');
    final t = tm.transfers.single;
    await waitFor(() => t.transferred > 4 << 20);
    tm.pause(t.id);
    await waitFor(() => t.status == TransferStatus.paused);
    expect(t.uploadUrl, startsWith('/api/uploads/')); // path only

    api.baseUrl = Uri.parse('$b/'); // "left home"
    tm.resume(t.id);
    await waitFor(() => t.status == TransferStatus.done);
    expect(
      File('${tmp.path}/data/files/buyuk.bin').readAsBytesSync(),
      src.readAsBytesSync(),
    );
    tm.dispose();
    api.close();
  });

  test('home network addresses come before Tailscale', () {
    expect(
      ApiClient.orderUrls([
        'http://100.101.102.103:8080',
        'http://example.com:8080',
        'http://192.168.1.50:8080',
      ]),
      [
        'http://192.168.1.50:8080/',
        'http://100.101.102.103:8080/',
        'http://example.com:8080/',
      ],
    );
    expect(
      ApiClient('http://100.101.102.103:8080', 't').connectionLabel,
      'Tailscale (100.101.102.103)',
    );
  });
}
