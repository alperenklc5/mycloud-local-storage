// Runs the real Go server (../server) and drives TransferManager against it.
// Requires `go` on PATH.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mycloud/api/client.dart';
import 'package:mycloud/transfers/transfer.dart';
import 'package:mycloud/transfers/transfer_manager.dart';

late Process server;
late Directory tmp;
late ApiClient api;
const port = 18181;
const token = 'test';

Future<void> waitFor(
  bool Function() cond, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

File makeFile(String name, int size) {
  final rnd = Random(size);
  final f = File('${tmp.path}/src/$name')..createSync(recursive: true);
  f.writeAsBytesSync(List.generate(size, (_) => rnd.nextInt(256)));
  return f;
}

void main() {
  setUpAll(() async {
    tmp = await Directory.systemTemp.createTemp('mycloud_test');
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
        'MYCLOUD_ADDR': '127.0.0.1:$port',
        'MYCLOUD_DATA': '${tmp.path}/data',
        'MYCLOUD_TOKEN': token,
      },
    );
    api = ApiClient('http://127.0.0.1:$port', token);
    for (var i = 0; i < 100; i++) {
      try {
        await api.health();
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    fail('server did not start');
  });

  tearDownAll(() async {
    server.kill();
    api.close();
    await tmp.delete(recursive: true);
  });

  test('uploads several files, one at most N at a time', () async {
    final tm = TransferManager(api, maxConcurrent: 2);
    final files = [for (var i = 0; i < 5; i++) makeFile('foto$i.jpg', 200000)];
    var maxRunning = 0;
    tm.addListener(() => maxRunning = max(maxRunning, tm.summary.running));

    await tm.addUploads(files.map((f) => f.path).toList(), '/Toplu');
    await waitFor(() => tm.summary.done == 5);

    expect(maxRunning, lessThanOrEqualTo(2));
    // The recursive listing used by phone backup sees all of them.
    final tree = await api.tree('/');
    expect(tree.where((p) => p.startsWith('/Toplu/')).length, 5);
    expect(await api.tree('/YokBoyleKlasor'), isEmpty);
    final listed = await api.list('/Toplu');
    expect(listed.map((e) => e.name).toSet(), {
      'foto0.jpg',
      'foto1.jpg',
      'foto2.jpg',
      'foto3.jpg',
      'foto4.jpg',
    });
    tm.dispose();
  });

  test('pause mid-upload, resume, file arrives intact', () async {
    final tm = TransferManager(api);
    final src = makeFile('buyuk.bin', 64 * 1024 * 1024);
    await tm.addUploads([src.path], '/Video');
    final t = tm.transfers.single;

    await waitFor(() => t.transferred > 8 * 1024 * 1024);
    tm.pause(t.id);
    await waitFor(() => t.status == TransferStatus.paused);
    final pausedAt = t.transferred;
    expect(pausedAt, lessThan(t.size));
    expect(t.uploadUrl, isNotNull);

    tm.resume(t.id);
    await waitFor(
      () => t.status == TransferStatus.done,
      timeout: const Duration(seconds: 60),
    );

    final stored = File('${tmp.path}/data/files/Video/buyuk.bin')
        .readAsBytesSync();
    expect(stored.length, src.lengthSync());
    expect(stored, src.readAsBytesSync());
    tm.dispose();
  });

  test('queue survives an app restart and continues', () async {
    final state = File('${tmp.path}/state.json');
    final src = makeFile('restart.bin', 48 * 1024 * 1024);

    final first = await TransferManager.load(api, state);
    await first.addUploads([src.path], '/Restart');
    final t = first.transfers.single;
    await waitFor(() => t.transferred > 4 * 1024 * 1024);
    first.dispose(); // simulates closing the app mid-upload
    await waitFor(
      () =>
          state.existsSync() && state.readAsStringSync().contains('uploadUrl'),
    );

    final second = await TransferManager.load(api, state);
    final t2 = second.transfers.single;
    await waitFor(
      () => t2.status == TransferStatus.done,
      timeout: const Duration(seconds: 60),
    );
    expect(
      File('${tmp.path}/data/files/Restart/restart.bin').lengthSync(),
      src.lengthSync(),
    );
    second.dispose();
  });

  test('download resumes from a partial file', () async {
    final src = makeFile('indir.bin', 3 * 1024 * 1024);
    final up = TransferManager(api);
    await up.addUploads([src.path], '/Dl');
    await waitFor(() => up.summary.done == 1);
    up.dispose();

    final dest = Directory('${tmp.path}/downloads')..createSync();
    // Pretend a previous download stopped after 1 MB.
    File('${dest.path}/indir.bin.part')
        .writeAsBytesSync(src.readAsBytesSync().sublist(0, 1024 * 1024));

    final tm = TransferManager(api);
    final entry = (await api.list('/Dl')).single;
    tm.addDownload(entry, dest.path);
    final t = tm.transfers.single;
    await waitFor(() => t.status == TransferStatus.done);
    expect(File(t.localPath).readAsBytesSync(), src.readAsBytesSync());
    tm.dispose();
  });

  test('wrong token fails without endless retries', () async {
    final bad = ApiClient('http://127.0.0.1:$port', 'yanlis');
    final tm = TransferManager(bad);
    await tm.addUploads([makeFile('x.txt', 10).path], '/');
    final t = tm.transfers.single;
    await waitFor(() => t.status == TransferStatus.failed);
    expect(t.error, contains('Yetkisiz'));
    tm.dispose();
    bad.close();
  });

  test('cache copies of picked files are deleted after upload', () async {
    final temp = Directory('${tmp.path}/picked')..createSync();
    final copy = File('${temp.path}/kopya.jpg')..writeAsBytesSync([1, 2, 3]);
    final keep = makeFile('kalsin.jpg', 3);
    final tm = TransferManager(api, tempDir: temp);
    await tm.addUploads([copy.path, keep.path], '/Temp');
    await waitFor(() => tm.summary.done == 2);
    await waitFor(() => !copy.existsSync());
    expect(keep.existsSync(), isTrue); // the user's own files are never touched
    tm.dispose();
  });
}
