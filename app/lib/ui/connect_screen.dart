import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../api/client.dart';
import 'pair.dart';

/// Asks for the server address and token, and checks them before saving.
class ConnectScreen extends StatefulWidget {
  final String initialUrl;
  final String initialToken;
  final void Function(String url, String token) onConnected;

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

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final url = _url.text.trim();
    final token = _token.text.trim();
    final api = ApiClient(url, token);
    try {
      await api.health();
      await api.list('/'); // also checks the token
      widget.onConnected(url, token);
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      api.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _scan() async {
    final res = await Navigator.of(context).push<(String, String)>(
      MaterialPageRoute(builder: (_) => const ScanPairPage()),
    );
    if (res == null) return;
    _url.text = res.$1;
    _token.text = res.$2;
    await _connect();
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
                    helperText: 'Tailscale IP\'si veya localhost',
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
