import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api/client.dart';
import 'backup/backup_service.dart';
import 'media/media.dart';
import 'transfers/transfer_manager.dart';
import 'ui/connect_screen.dart';
import 'ui/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const MyCloudApp());
}

class MyCloudApp extends StatefulWidget {
  const MyCloudApp({super.key});

  @override
  State<MyCloudApp> createState() => _MyCloudAppState();
}

class _MyCloudAppState extends State<MyCloudApp> {
  SharedPreferences? _prefs;
  ApiClient? _api;
  TransferManager? _transfers;
  ThumbCache? _thumbs;
  BackupService? _backup;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _prefs = await SharedPreferences.getInstance();
    final url = _prefs!.getString('serverUrl');
    final token = _prefs!.getString('token') ?? '';
    if (url != null) await _connect(url, token, save: false);
    setState(() => _ready = true);
  }

  Future<void> _connect(String url, String token, {bool save = true}) async {
    if (save) {
      await _prefs!.setString('serverUrl', url);
      await _prefs!.setString('token', token);
    }
    final api = ApiClient(url, token);
    final dir = await getApplicationSupportDirectory();
    final tmp = await getTemporaryDirectory();
    final tm = await TransferManager.load(
      api,
      File(p.join(dir.path, 'transfers.json')),
      tempDir: Directory(p.join(tmp.path, 'picked')),
    );
    final cacheDir = await getApplicationCacheDirectory();
    final thumbs = ThumbCache(api, Directory(p.join(cacheDir.path, 'thumbs')));
    setState(() {
      _api = api;
      _transfers = tm;
      _thumbs = thumbs;
      _backup = Platform.isAndroid ? BackupService(api, tm, _prefs!) : null;
    });
  }

  Future<void> _disconnect() async {
    _transfers?.pauseAll();
    _transfers?.dispose();
    _api?.close();
    await _prefs!.remove('serverUrl');
    setState(() {
      _api = null;
      _transfers = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MyCloud',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: !_ready
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : _api == null
          ? ConnectScreen(
              initialToken: _prefs?.getString('token') ?? '',
              onConnected: (url, token) => _connect(url, token),
            )
          : HomeScreen(
              key: ValueKey(_api),
              api: _api!,
              transfers: _transfers!,
              thumbs: _thumbs!,
              backup: _backup,
              onDisconnect: _disconnect,
            ),
    );
  }
}
