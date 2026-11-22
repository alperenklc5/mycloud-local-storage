import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mycloud/api/client.dart';
import 'package:mycloud/media/media.dart';
import 'package:mycloud/transfers/transfer_manager.dart';
import 'package:mycloud/ui/home_screen.dart';

/// In-memory stand-in for the server that records every call.
class FakeApi extends ApiClient {
  FakeApi() : super('http://fake', '');

  final calls = <String>[];
  final Map<String, List<Entry>> folders = {
    '/': [
      _e('Arşiv', dir: true),
      _e('.Gizli', dir: true, hidden: true),
      _e('a.txt'),
      _e('b.txt'),
      _e('c.txt'),
    ],
    '/Arşiv': [],
  };

  static Entry _e(String name, {bool dir = false, bool hidden = false}) =>
      Entry(
        name: name,
        path: '/$name',
        isDir: dir,
        size: 10,
        modTime: DateTime(2026),
        hidden: hidden,
      );

  @override
  Future<List<Entry>> list(String path, {bool hidden = false}) async =>
      (folders[path] ?? []).where((e) => hidden || !e.hidden).toList();

  @override
  Future<String> copy(String from, String toDir) async {
    calls.add('copy $from -> $toDir');
    return '$toDir/x';
  }

  @override
  Future<void> move(String from, String to) async =>
      calls.add('move $from -> $to');

  @override
  Future<void> delete(String path) async => calls.add('delete $path');

  @override
  Future<String> setHidden(String path, bool hidden) async {
    calls.add('hide $path $hidden');
    return path;
  }
}

Future<FakeApi> pump(
  WidgetTester tester, {
  Size size = const Size(1400, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = FakeApi();
  await tester.pumpWidget(
    MaterialApp(
      home: HomeScreen(
        api: api,
        transfers: TransferManager(api),
        thumbs: ThumbCache(api, Directory.systemTemp),
        onDisconnect: () {},
        enableDrop: false,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return api;
}

Future<void> ctrlTap(WidgetTester tester, Finder f) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.tap(f);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

Future<void> key(
  WidgetTester tester,
  LogicalKeyboardKey k, {
  bool ctrl = false,
}) async {
  if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(k);
  if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('hidden folder is not shown until asked', (tester) async {
    await pump(tester);
    expect(find.text('a.txt'), findsOneWidget);
    expect(find.text('Gizli'), findsNothing);
  });

  testWidgets('Ctrl+click selects several, Shift+click selects a range', (
    tester,
  ) async {
    await pump(tester);
    await ctrlTap(tester, find.text('a.txt'));
    await ctrlTap(tester, find.text('c.txt'));
    expect(find.text('2 seçildi'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.escape);
    expect(find.textContaining('seçildi'), findsNothing);

    await ctrlTap(tester, find.text('a.txt'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tap(find.text('c.txt'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.text('3 seçildi'), findsOneWidget);
  });

  testWidgets('copy with Ctrl+C, paste into another folder with Ctrl+V', (
    tester,
  ) async {
    final api = await pump(tester);
    await ctrlTap(tester, find.text('a.txt'));
    await ctrlTap(tester, find.text('b.txt'));
    await key(tester, LogicalKeyboardKey.keyC, ctrl: true);
    expect(find.textContaining('2 öğe kopyalanacak'), findsOneWidget);

    await tester.tap(find.text('Arşiv'));
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.keyV, ctrl: true);
    expect(api.calls, ['copy /a.txt -> /Arşiv', 'copy /b.txt -> /Arşiv']);
  });

  testWidgets('cut + paste moves, then the paste bar goes away', (
    tester,
  ) async {
    final api = await pump(tester);
    await ctrlTap(tester, find.text('c.txt'));
    await key(tester, LogicalKeyboardKey.keyX, ctrl: true);
    await tester.tap(find.text('Arşiv'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Buraya yapıştır'));
    await tester.pumpAndSettle();
    expect(api.calls, ['move /c.txt -> /Arşiv/c.txt']);
    expect(find.text('Buraya yapıştır'), findsNothing);
  });

  testWidgets('Delete asks first, then deletes the selection', (tester) async {
    final api = await pump(tester);
    await ctrlTap(tester, find.text('a.txt'));
    await ctrlTap(tester, find.text('b.txt'));
    await key(tester, LogicalKeyboardKey.delete);
    expect(
      find.textContaining('2 öğe kalıcı olarak silinecek'),
      findsOneWidget,
    );
    expect(api.calls, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, 'Sil'));
    await tester.pumpAndSettle();
    expect(api.calls, ['delete /a.txt', 'delete /b.txt']);
  });

  testWidgets('right-click menu hides an item', (tester) async {
    final api = await pump(tester);
    await tester.tap(find.text('b.txt'), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Kopyala'), findsOneWidget);
    await tester.tap(find.text('Gizle'));
    await tester.pumpAndSettle();
    expect(api.calls, ['hide /b.txt true']);
  });

  testWidgets('right-click on empty space shows folder menu', (tester) async {
    await pump(tester);
    await tester.tapAt(const Offset(700, 800), buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(find.text('Yeni klasör'), findsWidgets);
    expect(find.text('Gizlileri göster'), findsOneWidget);
    await tester.tap(find.text('Gizlileri göster'));
    await tester.pumpAndSettle();
    expect(find.text('Gizli'), findsOneWidget);
  });

  testWidgets('phone size: selection bar fits and back goes up a folder', (
    tester,
  ) async {
    await pump(tester, size: const Size(360, 780));
    await tester.longPress(find.text('a.txt'));
    await tester.pumpAndSettle();
    expect(find.text('1 seçildi'), findsOneWidget);
    expect(tester.takeException(), isNull); // no layout overflow

    // Back clears the selection first...
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.textContaining('seçildi'), findsNothing);

    // ...then goes up from a subfolder instead of closing the app.
    await tester.tap(find.text('Arşiv'));
    await tester.pumpAndSettle();
    expect(find.text('a.txt'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('a.txt'), findsOneWidget);
  });
}
