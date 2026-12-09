import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../api/client.dart';
import '../backup/backup_service.dart';
import '../media/media.dart';
import '../transfers/transfer.dart';
import '../transfers/transfer_manager.dart';
import 'entry_tile.dart';
import 'backup_screen.dart';
import 'media_viewer.dart';
import 'pair.dart';
import 'transfers_panel.dart';

/// Items copied or cut, waiting to be pasted into another folder.
class _Clipboard {
  final List<Entry> items;
  final bool cut;
  const _Clipboard(this.items, {required this.cut});
}

enum _Act {
  open,
  download,
  rename,
  copy,
  cut,
  paste,
  hide,
  unhide,
  delete,
  upload,
  newFolder,
  selectAll,
  toggleHidden,
  refresh,
}

/// File browser.
///
/// Selecting: Ctrl+click / Shift+click on desktop, long press on phones, or
/// the round check mark on a tile. Right-click opens a menu for the item (or
/// for the whole selection); right-click on empty space opens a folder menu.
/// Shortcuts: Ctrl+A, Ctrl+C, Ctrl+X, Ctrl+V, Delete, F2, Esc, Backspace.
class HomeScreen extends StatefulWidget {
  final ApiClient api;
  final TransferManager transfers;
  final ThumbCache thumbs;
  final VoidCallback onDisconnect;

  /// Phone backup; null on desktop.
  final BackupService? backup;

  /// Desktop drag-and-drop; off in widget tests (no native plugin there).
  final bool enableDrop;

  const HomeScreen({
    super.key,
    required this.api,
    required this.transfers,
    required this.thumbs,
    required this.onDisconnect,
    this.enableDrop = true,
    this.backup,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _scaffold = GlobalKey<ScaffoldState>();
  final _focus = FocusNode();
  String _path = '/';
  List<Entry> _entries = [];
  bool _loading = true;
  bool _busy = false;
  String? _error;
  bool _dragging = false;
  bool _panelOpen = true; // docked panel on wide screens
  bool _grid = true;
  bool _showHidden = false;

  final Set<String> _selected = {};
  int? _anchor; // index of the last plainly-selected item, for Shift+click
  _Clipboard? _clip;

  StreamSubscription<Transfer>? _sub;
  AppLifecycleListener? _lifecycle;
  Timer? _refreshDebounce;

  ApiClient get api => widget.api;
  TransferManager get tm => widget.transfers;
  ThumbCache get thumbs => widget.thumbs;

  @override
  void initState() {
    super.initState();
    _load();
    // Phone backup: check for new photos on start and whenever the app
    // comes back to the foreground (at most every 15 minutes).
    widget.backup?.maybeRun();
    _lifecycle = AppLifecycleListener(onResume: _onResume);
    // Refresh the listing when uploads into the current folder finish,
    // batched so 50 photos cause a few refreshes, not 50.
    _sub = tm.completed.listen((t) {
      if (t.kind == TransferKind.upload && t.remotePath == _path) {
        _refreshDebounce?.cancel();
        _refreshDebounce = Timer(
          const Duration(milliseconds: 600),
          () => _load(quiet: true),
        );
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _lifecycle?.dispose();
    _refreshDebounce?.cancel();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    try {
      final entries = await api.list(_path, hidden: _showHidden);
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _error = null;
        // Drop selections that no longer exist.
        _selected.retainAll(entries.map((e) => e.path));
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _open(String path) {
    setState(() {
      _path = path;
      _selected.clear();
      _anchor = null;
    });
    _load();
  }

  String _join(String name) => _path == '/' ? '/$name' : '$_path/$name';

  String get _parent {
    final i = _path.lastIndexOf('/');
    return i <= 0 ? '/' : _path.substring(0, i);
  }

  List<Entry> get _selection =>
      _entries.where((e) => _selected.contains(e.path)).toList();

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
      );
  }

  // ------------------------------------------------------------- selection

  void _onTap(Entry e) {
    final keys = HardwareKeyboard.instance;
    final i = _entries.indexOf(e);
    if (keys.isShiftPressed && _anchor != null) {
      final from = _anchor!.clamp(0, _entries.length - 1);
      final (a, b) = from < i ? (from, i) : (i, from);
      setState(() {
        if (!keys.isControlPressed) _selected.clear();
        for (var k = a; k <= b; k++) {
          _selected.add(_entries[k].path);
        }
      });
    } else if (keys.isControlPressed || keys.isMetaPressed) {
      _toggle(e);
    } else if (_selected.isNotEmpty) {
      _toggle(e); // in selection mode a tap adds/removes
    } else {
      _openEntry(e);
    }
  }

  void _toggle(Entry e) {
    setState(() {
      if (!_selected.remove(e.path)) _selected.add(e.path);
      _anchor = _entries.indexOf(e);
    });
  }

  void _selectAll() => setState(() {
    _selected
      ..clear()
      ..addAll(_entries.map((e) => e.path));
  });

  void _clearSelection() => setState(() {
    _selected.clear();
    _anchor = null;
  });

  // --------------------------------------------------------------- actions

  Future<void> _pickAndUpload() async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    final paths = <String>[];
    final copies = picked.where((f) => f.path == null).toList();
    if (copies.isNotEmpty) setState(() => _busy = true);
    try {
      for (final f in picked) {
        final path = f.path;
        if (path != null) {
          paths.add(path);
        } else if (tm.tempDir != null) {
          // Android gives content:// URIs; copy them so the upload can be
          // resumed later from a real file.
          final dir = Directory(
            '${tm.tempDir!.path}/${DateTime.now().microsecondsSinceEpoch}',
          );
          await dir.create(recursive: true);
          final dest = File('${dir.path}/${f.name}');
          final sink = dest.openWrite();
          await sink.addStream(f.xFile.openRead());
          await sink.close();
          paths.add(dest.path);
        }
      }
    } catch (e) {
      _toast('Dosya okunamadı: $e');
    } finally {
      if (mounted && copies.isNotEmpty) setState(() => _busy = false);
    }
    if (paths.isNotEmpty) await _enqueue(paths);
  }

  Future<void> _enqueue(List<String> paths) async {
    // Folders dropped onto the window are expanded into their files,
    // keeping the folder structure on the server.
    final files = <String>[];
    final dirs = <String, String>{}; // local file -> remote dir
    for (final path in paths) {
      if (await FileSystemEntity.isDirectory(path)) {
        final root = Directory(path);
        final rootName = root.uri.pathSegments.where((s) => s.isNotEmpty).last;
        await for (final e in root.list(recursive: true, followLinks: false)) {
          if (e is! File) continue;
          final rel = e.parent.path.substring(root.path.length);
          final remoteDir =
              _join(rootName) + rel.replaceAll(Platform.pathSeparator, '/');
          dirs[e.path] = remoteDir;
        }
      } else {
        files.add(path);
      }
    }
    if (files.isNotEmpty) await tm.addUploads(files, _path);
    for (final entry in dirs.entries) {
      await tm.addUploads([entry.key], entry.value);
    }
    // No pop-up here: the transfers panel / bottom bar already shows it.
    if (_wide && !_panelOpen && mounted) setState(() => _panelOpen = true);
  }

  void _openEntry(Entry e) {
    if (e.isDir) return _open(e.path);
    if (mediaKindOf(e.name) == MediaKind.none) {
      _download([e]);
      return;
    }
    final media = _entries
        .where((x) => !x.isDir && mediaKindOf(x.name) != MediaKind.none)
        .toList();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MediaViewer(
          api: api,
          cache: thumbs,
          items: media,
          initialIndex: media.indexOf(e),
          onDownload: (x) => _download([x]),
        ),
      ),
    );
  }

  Future<void> _download(List<Entry> items) async {
    final files = items.where((e) => !e.isDir).toList();
    if (files.isEmpty) {
      _toast('Klasör indirme henüz desteklenmiyor');
      return;
    }
    final dir =
        await getDownloadsDirectory() ??
        await getApplicationDocumentsDirectory();
    for (final e in files) {
      tm.addDownload(e, dir.path);
    }
    if (files.length < items.length) {
      _toast('${files.length} dosya indiriliyor (klasörler atlandı)');
    }
    _showTransfers();
  }

  Future<void> _newFolder() async {
    final name = await _prompt('Yeni klasör', '');
    if (name == null || name.isEmpty) return;
    await _run(() => api.mkdir(_join(name)));
  }

  Future<void> _rename(Entry e) async {
    final name = await _prompt('Yeniden adlandır', e.displayName);
    if (name == null || name.isEmpty || name == e.displayName) return;
    // Keep hidden entries hidden.
    await _run(() => api.move(e.path, _join(e.hidden ? '.$name' : name)));
  }

  Future<void> _delete(List<Entry> items) async {
    if (items.isEmpty) return;
    final what = items.length == 1
        ? '"${items.first.displayName}"${items.first.isDir ? ' klasörü (içindekilerle birlikte)' : ''}'
        : '${items.length} öğe';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Silinsin mi?'),
        content: Text('$what kalıcı olarak silinecek. Bu geri alınamaz.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sil'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _batch(items, (e) => api.delete(e.path), done: 'silindi');
    _clearSelection();
  }

  Future<void> _setHidden(List<Entry> items, bool hidden) async {
    await _batch(
      items,
      (e) => api.setHidden(e.path, hidden),
      done: hidden ? 'gizlendi' : 'görünür yapıldı',
    );
    _clearSelection();
    if (hidden && !_showHidden) {
      _toast(
        '${items.length} öğe gizlendi. Görmek için menüden "Gizlileri göster".',
      );
    }
  }

  void _copy(List<Entry> items, {required bool cut}) {
    if (items.isEmpty) return;
    setState(() {
      _clip = _Clipboard(List.of(items), cut: cut);
      _selected.clear();
    });
  }

  /// Pastes the clipboard into [into] (default: the open folder).
  Future<void> _paste({String? into}) async {
    final clip = _clip;
    if (clip == null) return;
    final dest = into ?? _path;
    String target(Entry e) => dest == '/' ? '/${e.name}' : '$dest/${e.name}';
    if (clip.cut) {
      // Moving into the folder it already lives in changes nothing.
      final items = clip.items.where((e) => e.parent != dest).toList();
      await _batch(items, (e) => api.move(e.path, target(e)), done: 'taşındı');
      setState(() => _clip = null);
    } else {
      await _batch(
        clip.items,
        (e) => api.copy(e.path, dest),
        done: 'kopyalandı',
      );
    }
  }

  /// Runs [op] for each item, then reports one summary instead of one
  /// message per file.
  Future<void> _batch(
    List<Entry> items,
    Future<void> Function(Entry) op, {
    required String done,
  }) async {
    if (items.isEmpty) return;
    setState(() => _busy = true);
    final errors = <String>[];
    for (final e in items) {
      try {
        await op(e);
      } catch (err) {
        errors.add('${e.displayName}: $err');
      }
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await _load(quiet: true);
    final ok = items.length - errors.length;
    if (errors.isEmpty) {
      _toast(items.length == 1 ? '1 öğe $done' : '$ok öğe $done');
    } else {
      _toast(
        '$ok öğe $done, ${errors.length} hata: ${errors.first}'
        '${errors.length > 1 ? ' …' : ''}',
      );
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
      await _load(quiet: true);
    } catch (e) {
      _toast(e.toString());
    }
  }

  Future<String?> _prompt(String title, String initial) {
    final c = TextEditingController(text: initial);
    // Select the name without the extension, like file managers do.
    final dot = initial.lastIndexOf('.');
    c.selection = TextSelection(
      baseOffset: 0,
      extentOffset: dot > 0 ? dot : initial.length,
    );
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text.trim()),
            child: const Text('Tamam'),
          ),
        ],
      ),
    );
  }

  bool get _wide => MediaQuery.sizeOf(context).width >= 1000;

  void _showTransfers() {
    if (_wide) {
      setState(() => _panelOpen = true);
    } else {
      _scaffold.currentState?.openEndDrawer();
    }
  }

  // ----------------------------------------------------------------- menus

  void _do(_Act a, List<Entry> items) {
    switch (a) {
      case _Act.open:
        _openEntry(items.first);
      case _Act.download:
        _download(items);
      case _Act.rename:
        _rename(items.first);
      case _Act.copy:
        _copy(items, cut: false);
      case _Act.cut:
        _copy(items, cut: true);
      case _Act.paste:
        _paste();
      case _Act.hide:
        _setHidden(items, true);
      case _Act.unhide:
        _setHidden(items, false);
      case _Act.delete:
        _delete(items);
      case _Act.upload:
        _pickAndUpload();
      case _Act.newFolder:
        _newFolder();
      case _Act.selectAll:
        _selectAll();
      case _Act.toggleHidden:
        setState(() => _showHidden = !_showHidden);
        _load(quiet: true);
      case _Act.refresh:
        _load();
    }
  }

  PopupMenuItem<_Act> _item(
    _Act value,
    IconData icon,
    String label, {
    String? shortcut,
    bool danger = false,
  }) {
    final color = danger ? Theme.of(context).colorScheme.error : null;
    return PopupMenuItem(
      value: value,
      height: 40,
      child: Row(
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Text(label, style: TextStyle(color: color)),
          ),
          if (shortcut != null)
            Text(shortcut, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }

  List<PopupMenuEntry<_Act>> _itemMenu(List<Entry> items) {
    final single = items.length == 1 ? items.first : null;
    final allHidden = items.every((e) => e.hidden);
    final anyFile = items.any((e) => !e.isDir);
    return [
      if (single != null)
        _item(
          _Act.open,
          single.isDir ? Icons.folder_open : Icons.open_in_new,
          'Aç',
        ),
      if (anyFile)
        _item(
          _Act.download,
          Icons.download,
          items.length > 1 ? 'İndir (${items.length})' : 'İndir',
        ),
      if (single != null)
        _item(
          _Act.rename,
          Icons.drive_file_rename_outline,
          'Yeniden adlandır',
          shortcut: 'F2',
        ),
      const PopupMenuDivider(),
      _item(_Act.copy, Icons.copy, 'Kopyala', shortcut: 'Ctrl+C'),
      _item(_Act.cut, Icons.content_cut, 'Kes (taşı)', shortcut: 'Ctrl+X'),
      if (_clip != null && single?.isDir == true)
        _item(_Act.paste, Icons.content_paste, 'Bu klasöre yapıştır'),
      allHidden
          ? _item(_Act.unhide, Icons.visibility, 'Göster (gizlemeyi kaldır)')
          : _item(_Act.hide, Icons.visibility_off, 'Gizle'),
      const PopupMenuDivider(),
      _item(
        _Act.delete,
        Icons.delete_outline,
        items.length > 1 ? 'Sil (${items.length})' : 'Sil',
        shortcut: 'Del',
        danger: true,
      ),
    ];
  }

  List<PopupMenuEntry<_Act>> _folderMenu() => [
    _item(_Act.upload, Icons.upload, 'Dosya yükle'),
    _item(_Act.newFolder, Icons.create_new_folder_outlined, 'Yeni klasör'),
    if (_clip != null)
      _item(
        _Act.paste,
        Icons.content_paste,
        'Yapıştır (${_clip!.items.length})',
        shortcut: 'Ctrl+V',
      ),
    const PopupMenuDivider(),
    _item(_Act.selectAll, Icons.select_all, 'Tümünü seç', shortcut: 'Ctrl+A'),
    _item(
      _Act.toggleHidden,
      _showHidden ? Icons.visibility_off : Icons.visibility,
      _showHidden ? 'Gizlileri sakla' : 'Gizlileri göster',
    ),
    _item(_Act.refresh, Icons.refresh, 'Yenile'),
  ];

  Future<void> _showMenuAt(
    Offset at,
    List<PopupMenuEntry<_Act>> items,
    List<Entry> targets,
  ) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final v = await showMenu<_Act>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(at.dx, at.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: items,
    );
    if (v == null) return;
    // A folder's "paste here" pastes into that folder.
    if (v == _Act.paste && targets.length == 1 && targets.first.isDir) {
      await _paste(into: targets.first.path);
      return;
    }
    _do(v, targets);
  }

  void _itemContextMenu(Entry e, Offset at) {
    // Right-clicking outside the selection selects just that item,
    // like desktop file managers.
    if (!_selected.contains(e.path)) {
      setState(() {
        _selected
          ..clear()
          ..add(e.path);
        _anchor = _entries.indexOf(e);
      });
    }
    final targets = _selection;
    _showMenuAt(at, _itemMenu(targets), targets);
  }

  // ------------------------------------------------------------- shortcuts

  Map<ShortcutActivator, VoidCallback> get _shortcuts => {
    const SingleActivator(LogicalKeyboardKey.keyA, control: true): _selectAll,
    const SingleActivator(LogicalKeyboardKey.keyC, control: true): () =>
        _copy(_selection, cut: false),
    const SingleActivator(LogicalKeyboardKey.keyX, control: true): () =>
        _copy(_selection, cut: true),
    const SingleActivator(LogicalKeyboardKey.keyV, control: true): () =>
        _paste(),
    const SingleActivator(LogicalKeyboardKey.delete): () => _delete(_selection),
    const SingleActivator(LogicalKeyboardKey.f2): () {
      if (_selected.length == 1) _rename(_selection.first);
    },
    const SingleActivator(LogicalKeyboardKey.escape): () {
      if (_selected.isNotEmpty) {
        _clearSelection();
      } else if (_clip != null) {
        setState(() => _clip = null);
      }
    },
    const SingleActivator(LogicalKeyboardKey.backspace): () {
      if (_path != '/') _open(_parent);
    },
    const SingleActivator(LogicalKeyboardKey.f5): _load,
  };

  // -------------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final wide = _wide;
    // Android back button: first clear the selection, then go up a folder,
    // and only leave the app from the top folder.
    return PopScope(
      canPop: _path == '/' && _selected.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selected.isNotEmpty) {
          _clearSelection();
        } else if (_path != '/') {
          _open(_parent);
        }
      },
      child: CallbackShortcuts(
        bindings: _shortcuts,
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          child: Scaffold(
            key: _scaffold,
            appBar: _selected.isEmpty ? _browseBar(wide) : _selectionBar(),
            endDrawer: wide
                ? null
                : Drawer(
                    width: MediaQuery.sizeOf(context).width * 0.92,
                    child: SafeArea(
                      child: TransfersPanel(
                        manager: tm,
                        onClose: () => Navigator.of(context).pop(),
                      ),
                    ),
                  ),
            floatingActionButton: _selected.isEmpty
                ? FloatingActionButton.extended(
                    onPressed: _pickAndUpload,
                    icon: const Icon(Icons.upload),
                    label: const Text('Yükle'),
                  )
                : null,
            bottomNavigationBar: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_clip != null) _pasteBar(),
                if (!wide) TransfersBar(manager: tm, onTap: _showTransfers),
              ],
            ),
            body: Column(
              children: [
                if (_busy) const LinearProgressIndicator(minHeight: 2),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(child: _dropZone(_body())),
                      if (wide && _panelOpen) ...[
                        const VerticalDivider(width: 1),
                        SizedBox(
                          width: 380,
                          child: TransfersPanel(
                            manager: tm,
                            onClose: () => setState(() => _panelOpen = false),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Back in the foreground: the network may have changed (left home,
  /// came back), so pick the best address again and refresh.
  Future<void> _onResume() async {
    await api.reselect();
    if (mounted) setState(() {});
    await _load(quiet: true);
    widget.backup?.maybeRun();
  }

  void _openBackup() {
    final b = widget.backup;
    if (b == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => BackupScreen(
          backup: b,
          onShowTransfers: () {
            Navigator.of(ctx).pop();
            _showTransfers();
          },
        ),
      ),
    );
  }

  bool get _narrow => MediaQuery.sizeOf(context).width < 600;

  bool get _isDesktop =>
      Platform.isLinux || Platform.isWindows || Platform.isMacOS;

  PreferredSizeWidget _browseBar(bool wide) {
    return AppBar(
      leading: _path == '/'
          ? const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.cloud))
          : IconButton(
              tooltip: 'Üst klasör (Backspace)',
              icon: const Icon(Icons.arrow_upward),
              onPressed: () => _open(_parent),
            ),
      title: _Breadcrumbs(path: _path, onTap: _open),
      actions: [
        IconButton(
          tooltip: _grid ? 'Liste görünümü' : 'Izgara görünümü',
          icon: Icon(_grid ? Icons.view_list : Icons.grid_view),
          onPressed: () => setState(() => _grid = !_grid),
        ),
        if (!_narrow)
          IconButton(
            tooltip: 'Yeni klasör',
            icon: const Icon(Icons.create_new_folder_outlined),
            onPressed: _newFolder,
          ),
        TransfersButton(
          manager: tm,
          onPressed: wide
              ? () => setState(() => _panelOpen = !_panelOpen)
              : _showTransfers,
        ),
        PopupMenuButton<Object>(
          onSelected: (v) {
            if (v == 'disconnect') {
              widget.onDisconnect();
            } else if (v == 'backup') {
              _openBackup();
            } else if (v == 'pair') {
              showPairDialog(
                context,
                api.candidates.map((u) => u.toString()).toList(),
                api.token,
              );
            } else if (v is _Act) {
              _do(v, const []);
            }
          },
          itemBuilder: (_) => [
            PopupMenuItem(
              enabled: false,
              height: 32,
              child: Text(
                'Bağlantı: ${api.connectionLabel}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            ..._folderMenu(),
            const PopupMenuDivider(),
            if (widget.backup != null)
              const PopupMenuItem(
                value: 'backup',
                child: Text('Otomatik yedekleme'),
              ),
            if (_isDesktop)
              const PopupMenuItem(
                value: 'pair',
                child: Text('Telefonu bağla (QR)'),
              ),
            const PopupMenuItem(
              value: 'disconnect',
              child: Text('Sunucu değiştir'),
            ),
          ],
        ),
      ],
    );
  }

  PreferredSizeWidget _selectionBar() {
    final items = _selection;
    final allHidden = items.isNotEmpty && items.every((e) => e.hidden);
    final scheme = Theme.of(context).colorScheme;
    return AppBar(
      backgroundColor: scheme.primaryContainer,
      leading: IconButton(
        tooltip: 'Seçimi kaldır (Esc)',
        icon: const Icon(Icons.close),
        onPressed: _clearSelection,
      ),
      title: Text('${_selected.length} seçildi'),
      actions: _narrow
          ? [
              IconButton(
                tooltip: 'İndir',
                icon: const Icon(Icons.download),
                onPressed: () => _download(items),
              ),
              IconButton(
                tooltip: 'Sil',
                icon: Icon(Icons.delete_outline, color: scheme.error),
                onPressed: () => _delete(items),
              ),
              PopupMenuButton<_Act>(
                onSelected: (a) => _do(a, items),
                itemBuilder: (_) => [
                  _item(_Act.selectAll, Icons.select_all, 'Tümünü seç'),
                  _item(_Act.copy, Icons.copy, 'Kopyala'),
                  _item(_Act.cut, Icons.content_cut, 'Kes (taşı)'),
                  allHidden
                      ? _item(_Act.unhide, Icons.visibility, 'Göster')
                      : _item(_Act.hide, Icons.visibility_off, 'Gizle'),
                  if (items.length == 1)
                    _item(
                      _Act.rename,
                      Icons.drive_file_rename_outline,
                      'Yeniden adlandır',
                    ),
                ],
              ),
            ]
          : [
              IconButton(
                tooltip: 'Tümünü seç (Ctrl+A)',
                icon: const Icon(Icons.select_all),
                onPressed: _selectAll,
              ),
              IconButton(
                tooltip: 'İndir',
                icon: const Icon(Icons.download),
                onPressed: () => _download(items),
              ),
              IconButton(
                tooltip: 'Kopyala (Ctrl+C)',
                icon: const Icon(Icons.copy),
                onPressed: () => _copy(items, cut: false),
              ),
              IconButton(
                tooltip: 'Kes / taşı (Ctrl+X)',
                icon: const Icon(Icons.content_cut),
                onPressed: () => _copy(items, cut: true),
              ),
              IconButton(
                tooltip: allHidden ? 'Göster' : 'Gizle',
                icon: Icon(allHidden ? Icons.visibility : Icons.visibility_off),
                onPressed: () => _setHidden(items, !allHidden),
              ),
              IconButton(
                tooltip: 'Sil (Del)',
                icon: Icon(Icons.delete_outline, color: scheme.error),
                onPressed: () => _delete(items),
              ),
            ],
    );
  }

  Widget _pasteBar() {
    final clip = _clip!;
    final n = clip.items.length;
    final what = n == 1 ? '"${clip.items.first.displayName}"' : '$n öğe';
    return Material(
      color: Theme.of(context).colorScheme.secondaryContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
          child: Row(
            children: [
              Icon(clip.cut ? Icons.content_cut : Icons.copy, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '$what ${clip.cut ? 'taşınacak' : 'kopyalanacak'}. '
                  'Hedef klasöre gidip yapıştır.',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _clip = null),
                child: const Text('Vazgeç'),
              ),
              FilledButton.icon(
                onPressed: _busy ? null : () => _paste(),
                icon: const Icon(Icons.content_paste),
                label: Text(_narrow ? 'Yapıştır' : 'Buraya yapıştır'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dropZone(Widget child) {
    if (!widget.enableDrop ||
        !(Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
      return child;
    }
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) => setState(() => _dragging = false),
      onDragDone: (d) async {
        setState(() => _dragging = false);
        await _enqueue(d.files.map((f) => f.path).toList());
      },
      child: Stack(
        children: [
          child,
          if (_dragging)
            Positioned.fill(
              child: Container(
                margin: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer
                      .withValues(alpha: 0.6),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.primary,
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(16),
                ),
                alignment: Alignment.center,
                child: Text(
                  'Yüklemek için bırak → $_path',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _body() {
    Widget content;
    if (_loading && _entries.isEmpty) {
      content = const Center(child: CircularProgressIndicator());
    } else if (_error != null) {
      content = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: _load, child: const Text('Tekrar dene')),
          ],
        ),
      );
    } else if (_entries.isEmpty) {
      content = const Center(
        child: Text(
          'Bu klasör boş.\nDosya sürükleyip bırakabilir ya da sağ tıklayabilirsin.',
          textAlign: TextAlign.center,
        ),
      );
    } else {
      content = RefreshIndicator(
        onRefresh: _load,
        child: _grid ? _gridView() : _listView(),
      );
    }
    // Right-click / long-press on empty space: folder menu. Taps on tiles
    // win the gesture arena, so this only fires between them.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapUp: (d) =>
          _showMenuAt(d.globalPosition, _folderMenu(), const []),
      onTap: _selected.isNotEmpty ? _clearSelection : null,
      child: content,
    );
  }

  TileActions get _tileActions => TileActions(
    onTap: _onTap,
    onToggleSelect: _toggle,
    onContextMenu: _itemContextMenu,
  );

  bool _isCut(Entry e) =>
      _clip?.cut == true && _clip!.items.any((x) => x.path == e.path);

  Widget _listView() {
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 88),
      itemCount: _entries.length,
      itemBuilder: (context, i) {
        final e = _entries[i];
        return ListTileView(
          key: ValueKey(e.path),
          entry: e,
          thumbs: thumbs,
          selected: _selected.contains(e.path),
          selecting: _selected.isNotEmpty,
          cut: _isCut(e),
          actions: _tileActions,
        );
      },
    );
  }

  Widget _gridView() {
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 88),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 170,
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
      ),
      itemCount: _entries.length,
      itemBuilder: (context, i) {
        final e = _entries[i];
        return GridTileView(
          key: ValueKey(e.path),
          entry: e,
          thumbs: thumbs,
          selected: _selected.contains(e.path),
          selecting: _selected.isNotEmpty,
          cut: _isCut(e),
          actions: _tileActions,
        );
      },
    );
  }
}

class _Breadcrumbs extends StatelessWidget {
  final String path;
  final void Function(String) onTap;
  const _Breadcrumbs({required this.path, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final parts = path.split('/').where((s) => s.isNotEmpty).toList();
    final crumbs = <Widget>[
      TextButton(onPressed: () => onTap('/'), child: const Text('MyCloud')),
    ];
    for (var i = 0; i < parts.length; i++) {
      final target = '/${parts.sublist(0, i + 1).join('/')}';
      final name = parts[i].startsWith('.') ? parts[i].substring(1) : parts[i];
      crumbs
        ..add(const Icon(Icons.chevron_right, size: 18))
        ..add(TextButton(onPressed: () => onTap(target), child: Text(name)));
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      reverse: true,
      child: Row(children: crumbs),
    );
  }
}
