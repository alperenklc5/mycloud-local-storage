import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../api/client.dart';
import 'pair.dart';

/// Asks for the server address and token, and checks them before saving.
class ConnectScreen extends StatefulWidget {
  final String initialUrl;
  final String initialToken;

  /// Called with the addresses (best first), token and server id.
  final void Function(List<String> urls, String token, String serverId)
  onConnected;

  const ConnectScreen({
    super.key,
    this.initialUrl = '',
    this.initialToken = '',
    required this.onConnected,
  });

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  late final _url = TextEditingController(text: widget.initialUrl);
  late final _token = TextEditingController(text: widget.initialToken);
  bool _busy = false;
  String? _error;

  Future<void> _connect({List<String> alternatives = const []}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    var url = _url.text.trim();
    if (url.isNotEmpty && !url.startsWith('http')) url = 'http://$url';
    final token = _token.text.trim();
    final api = ApiClient(url, token, alternatives: alternatives);
    try {
      if (!await api.reselect()) {
        throw ApiException(0, 'adres(ler) cevap vermedi');
      }
      await api.list('/'); // also checks the token
      widget.onConnected(
        api.candidates.map((u) => u.toString()).toList(),
        token,
        api.serverId ?? '',
      );
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      api.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _scan() async {
    final res = await Navigator.of(
      context,
    ).push<PairInfo>(MaterialPageRoute(builder: (_) => const ScanPairPage()));
    if (res == null) return;
    _url.text = res.urls.first;
    _token.text = res.token;
    await _connect(alternatives: res.urls.skip(1).toList());
  }

  bool get _hasCamera => Platform.isAndroid || Platform.isIOS;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(
                  Icons.cloud,
                  size: 64,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(height: 8),
                Text(
                  'MyCloud',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
                const SizedBox(height: 24),
                if (_hasCamera) ...[
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : _scan,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('QR kodu tara'),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Bilgisayardaki MyCloud: menü → "Telefonu bağla". '
                    'Ya da bilgileri elle gir:',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 16),
                ],
                TextField(
                  controller: _url,
                  decoration: const InputDecoration(
                    labelText: 'Sunucu adresi',
                    hintText: 'http://100.x.x.x:8080',
                    helperText:
                        'Ev ağı veya Tailscale adresi (ör. 100.x.x.x:8080)',
                    border: OutlineInputBorder(),
                  ),
                  keyboardType: TextInputType.url,
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _token,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Token',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _connect(),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _connect,
                  child: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Bağlan'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
