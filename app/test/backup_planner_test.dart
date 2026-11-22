import 'package:flutter_test/flutter_test.dart';
import 'package:mycloud/backup/planner.dart';

LocalMedia m(String dir, String name) =>
    LocalMedia(id: name, relativeDir: dir, name: name);

void main() {
  const root = '/Telefon_Yedekleri';

  test('mirrors phone folders under the root', () {
    expect(
      remoteDirFor(root, 'DCIM/Camera/'),
      '/Telefon_Yedekleri/DCIM/Camera',
    );
    expect(remoteDirFor('/', 'Pictures/'), '/Pictures');
    expect(remoteDirFor(root, ''), '/Telefon_Yedekleri');
    expect(remoteDirFor(root, '../../etc/'), '/Telefon_Yedekleri/etc');
  });

  test('only files missing on the server are planned', () {
    final plan = planBackup(
      root: root,
      local: [
        m('DCIM/Camera/', 'IMG_1.jpg'), // already backed up by the old app
        m('DCIM/Camera/', 'IMG_2.jpg'), // new
        m('Pictures/Screenshots/', 'S1.png'), // new
      ],
      serverPaths: ['/Telefon_Yedekleri/DCIM/Camera/IMG_1.jpg'],
    );
    expect(plan.map((p) => p.remotePath), [
      '/Telefon_Yedekleri/DCIM/Camera/IMG_2.jpg',
      '/Telefon_Yedekleri/Pictures/Screenshots/S1.png',
    ]);
  });

  test('files or folders hidden on the server still count as backed up', () {
    final plan = planBackup(
      root: root,
      local: [m('DCIM/Camera/', 'a.jpg'), m('Download/Özel/', 'b.jpg')],
      serverPaths: [
        '/Telefon_Yedekleri/DCIM/Camera/.a.jpg',
        '/Telefon_Yedekleri/Download/.Özel/b.jpg',
      ],
    );
    expect(plan, isEmpty);
  });

  test('queued uploads, duplicates and trash files are skipped', () {
    final plan = planBackup(
      root: root,
      local: [
        m('DCIM/Camera/', 'q.jpg'),
        m('DCIM/Camera/', 'n.jpg'),
        m('DCIM/Camera/', 'n.jpg'),
        m('DCIM/Camera/', '.trashed-123-x.jpg'),
      ],
      serverPaths: const [],
      alreadyQueued: ['/Telefon_Yedekleri/DCIM/Camera/q.jpg'],
    );
    expect(plan.map((p) => p.media.name), ['n.jpg']);
  });
}
