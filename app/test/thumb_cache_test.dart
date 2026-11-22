// Runs the real Go server (../server) and checks ThumbCache against it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mycloud/api/client.dart';
import 'package:mycloud/media/media.dart';

late Process server;
late Directory tmp;
late ApiClient api;
const port = 18182;

void main() {
  setUpAll(() async {
    tmp = await Directory.systemTemp.createTemp('mycloud_thumb');
    final bin = '${tmp.path}/mycloud';
    final build = await Process.run('go', [
      'build',
      '-o',
      bin,
      '.',
    ], workingDirectory: '../server');
    if (build.exitCode != 0) fail('go build failed: ${build.stderr}');
    final files = Directory('${tmp.path}/data/files')
      ..createSync(recursive: true);
    // A real test image and video made with ffmpeg.
    for (final args in [
      [
        '-f',
        'lavfi',
        '-i',
        'testsrc=size=1600x1200',
        '-frames:v',
        '1',
        '${files.path}/foto.jpg',
      ],
      [
        '-f',
        'lavfi',
        '-i',
        'testsrc=duration=2:size=640x360:rate=10',
        '-pix_fmt',
        'yuv420p',
        '${files.path}/klip.mp4',
      ],
    ]) {
      final r = await Process.run('ffmpeg', [
        '-hide_banner',
        '-loglevel',
        'error',
        ...args,
      ]);
      if (r.exitCode != 0) fail('ffmpeg: ${r.stderr}');
    }
    File('${files.path}/notlar.txt').writeAsStringSync('merhaba');

    server = await Process.start(
      bin,
      [],
      environment: {
        'MYCLOUD_ADDR': '127.0.0.1:$port',
        'MYCLOUD_DATA': '${tmp.path}/data',
        'MYCLOUD_TOKEN': 't',
      },
    );
    api = ApiClient('http://127.0.0.1:$port', 't');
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

  test(
    'photo and video thumbnails download once, then come from disk',
    () async {
      final cache = ThumbCache(api, Directory('${tmp.path}/cache'));
      final entries = {for (final e in await api.list('/')) e.name: e};

      final photo = await cache.get(entries['foto.jpg']!);
      final video = await cache.get(entries['klip.mp4']!);
      expect(photo, isNotNull);
      expect(video, isNotNull);
      expect(photo!.readAsBytesSync().sublist(0, 2), [0xFF, 0xD8]); // JPEG
      expect(cache.cached(entries['foto.jpg']!), isNotNull);

      final preview = await cache.get(entries['foto.jpg']!, preview: true);
      expect(preview!.lengthSync(), greaterThan(photo.lengthSync()));
    },
  );

  test('files without a preview return null instead of throwing', () async {
    final cache = ThumbCache(api, Directory('${tmp.path}/cache2'));
    final txt = (await api.list('/')).firstWhere((e) => e.name == 'notlar.txt');
    expect(await cache.get(txt), isNull);
  });

  test('many parallel requests are limited and all complete', () async {
    final cache = ThumbCache(
      api,
      Directory('${tmp.path}/cache3'),
      maxParallel: 2,
    );
    final photo = (await api.list('/')).firstWhere((e) => e.name == 'foto.jpg');
    final results = await Future.wait([
      for (var i = 0; i < 10; i++) cache.get(photo, preview: i.isEven),
    ]);
    expect(results.every((f) => f != null && f.existsSync()), isTrue);
  });

  test('media kinds', () {
    expect(mediaKindOf('IMG_0001.HEIC'), MediaKind.image);
    expect(mediaKindOf('video.MOV'), MediaKind.video);
    expect(mediaKindOf('rapor.pdf'), MediaKind.none);
    expect(mediaKindOf('README'), MediaKind.none);
  });
}
