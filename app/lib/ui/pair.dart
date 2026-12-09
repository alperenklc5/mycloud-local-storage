import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

// Pairing a phone: the desktop app shows a QR code holding the server
// addresses and token, the phone scans it. Typing a long token on a phone
// keyboard is no fun.

/// What a pairing QR code carries.
class PairInfo {
  final List<String> urls; // best first
  final String token;
  const PairInfo(this.urls, this.token);
}

String pairCode(List<String> urls, String token) => Uri(
  scheme: 'mycloud',
  host: 'connect',
  queryParameters: {
    'url': urls.first,
    if (urls.length > 1) 'alt': urls.skip(1).join(','),
    'token': token,
  },
).toString();

/// Returns the addresses and token of a valid pairing code, otherwise null.
PairInfo? parsePairCode(String raw) {
  final u = Uri.tryParse(raw.trim());
  if (u == null || u.scheme != 'mycloud' || u.host != 'connect') return null;
  final url = u.queryParameters['url'];
  final token = u.queryParameters['token'];
  if (url == null || token == null || !url.startsWith('http')) return null;
  final alt = (u.queryParameters['alt'] ?? '')
      .split(',')
      .where((a) => a.startsWith('http'));
  return PairInfo([url, ...alt], token);
}

Future<void> showPairDialog(
  BuildContext context,
  List<String> urls,
  String token,
) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Telefonu bağla'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(12),
              child: QrImageView(
                data: pairCode(urls, token),
                size: 260,
                backgroundColor: Colors.white,
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'Telefondaki MyCloud uygulamasında "QR kodu tara"ya dokun ve '
              'bu kodu okut. Kod sunucuya erişim anahtarını içerir; '
              'başkalarına gösterme.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            SelectableText(
              urls.join('\n'),
              textAlign: TextAlign.center,
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Kapat'),
        ),
      ],
    ),
  );
}

/// Full-screen camera that pops with (url, token) once a code is read.
class ScanPairPage extends StatefulWidget {
  const ScanPairPage({super.key});

  @override
  State<ScanPairPage> createState() => _ScanPairPageState();
}

class _ScanPairPageState extends State<ScanPairPage> {
  bool _done = false;
  String? _hint;

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final b in capture.barcodes) {
      final parsed = parsePairCode(b.rawValue ?? '');
      if (parsed != null) {
        _done = true;
        Navigator.of(context).pop(parsed);
        return;
      }
    }
    setState(() => _hint = 'Bu bir MyCloud kodu değil');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('QR kodu tara')),
      body: Stack(
        children: [
          MobileScanner(onDetect: _onDetect),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              margin: const EdgeInsets.all(24),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _hint ??
                    'Bilgisayardaki MyCloud: menü → "Telefonu bağla" '
                        'ile açılan kodu okut',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
