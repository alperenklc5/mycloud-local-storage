import 'dart:async';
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
    final legacy = _prefs!.getString('serverUrl');
    final urls = _prefs!.getStringList('serverUrls') ?? [?legacy];
    final token = _prefs!.getString('token') ?? '';
    final id = _prefs!.getString('serverId');
    if (urls.isNotEmpty) {
      await _connect(urls, token, id, save: false);
    }
    setState(() => _ready = true);
  }

  Future<void> _connect(
    List<String> urls,
    String token,
    String? serverId, {
    bool save = true,
  }) async {
    final api = ApiClient(
      urls.first,
      token,
      alternatives: urls.skip(1).toList(),
      serverId: (serverId?.isEmpty ?? true) ? null : serverId,
    );
    // Pick home network or Tailscale, whichever answers as this server.
    // Offline is fine: the app shows the error and transfers retry.
    await api.reselect();
    if (save) {
      await _prefs!.setString('token', token);
      await _saveAddresses(api);
    }
    unawaited(_learnAddresses(api));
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

  Future<void> _saveAddresses(ApiClient api) async {
    await _prefs!.setStringList(
      'serverUrls',
      api.candidates.map((u) => u.toString()).toList(),
    );
    if (api.serverId != null) {
      await _prefs!.setString('serverId', api.serverId!);
    }
  }

  /// Asks the server for all its addresses, so a phone paired at home also
  /// knows the Tailscale one (and the other way round).
  Future<void> _learnAddresses(ApiClient api) async {
    try {
      final more = await api.serverUrls();
      api.setCandidates(
        ApiClient.orderUrls([
          ...api.candidates.map((u) => u.toString()),
          ...more,
        ]),
      );
      await _saveAddresses(api);
    } catch (_) {
      // Offline or old server: keep what we have.
    }
  }

  Future<void> _disconnect() async {
    _transfers?.pauseAll();
    _transfers?.dispose();
    _api?.close();
    await _prefs!.remove('serverUrl');
    await _prefs!.remove('serverUrls');
    await _prefs!.remove('serverId');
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
              onConnected: (urls, token, id) => _connect(urls, token, id),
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
