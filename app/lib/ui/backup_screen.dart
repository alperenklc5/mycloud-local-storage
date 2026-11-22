import 'package:material_ui/material_ui.dart';
import 'package:photo_manager/photo_manager.dart';

import '../backup/backup_service.dart';
import '../util/format.dart';

/// Settings and status for automatic phone backup.
class BackupScreen extends StatefulWidget {
  final BackupService backup;
  final VoidCallback onShowTransfers;

  const BackupScreen({
    super.key,
    required this.backup,
    required this.onShowTransfers,
  });

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  List<(AssetPathEntity, int)>? _albums;
  bool _albumsLoading = false;

  BackupService get b => widget.backup;

  @override
  void initState() {
    super.initState();
    _loadAlbums();
  }

  Future<void> _loadAlbums() async {
    setState(() => _albumsLoading = true);
    try {
      if (await b.ensurePermission()) {
        final list = await b.albums();
        if (mounted) setState(() => _albums = list);
      }
    } finally {
      if (mounted) setState(() => _albumsLoading = false);
    }
  }

  Future<void> _editRoot() async {
    final c = TextEditingController(text: b.root);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Yedekleme klasörü'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(
            helperText: 'Telefondaki klasör yapısı bunun altına kopyalanır',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Vazgeç'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text),
            child: const Text('Kaydet'),
          ),
        ],
      ),
    );
    if (v != null) await b.setRoot(v.startsWith('/') ? v : '/$v');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: b,
      builder: (context, _) {
        final theme = Theme.of(context);
        final last = b.lastRun;
        return Scaffold(
          appBar: AppBar(title: const Text('Otomatik yedekleme')),
          body: ListView(
            children: [
              SwitchListTile(
                title: const Text('Fotoğrafları otomatik yedekle'),
                subtitle: const Text(
                  'Uygulama açıldığında yeni fotoğraf ve videolar sunucuya '
                  'yüklenir. Daha önce yedeklenenler tekrar gönderilmez.',
                ),
                value: b.enabled,
                onChanged: b.setEnabled,
              ),
              SwitchListTile(
                title: const Text('Videoları da yedekle'),
                value: b.videos,
                onChanged: (v) async {
                  await b.setVideos(v);
                  _loadAlbums();
                },
              ),
              ListTile(
                title: const Text('Sunucudaki klasör'),
                subtitle: Text(b.root),
                trailing: const Icon(Icons.edit),
                onTap: _editRoot,
              ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (b.running) ...[
                      const LinearProgressIndicator(),
                      const SizedBox(height: 8),
                    ],
                    if (b.status != null)
                      Text(b.status!, style: theme.textTheme.bodyMedium),
                    if (b.error != null) ...[
                      Text(
                        b.error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                      TextButton(
                        onPressed: b.openSettings,
                        child: const Text('İzin ayarlarını aç'),
                      ),
                    ],
                    if (last != null)
                      Text(
                        'Son kontrol: ${formatDate(last)}',
                        style: theme.textTheme.bodySmall,
                      ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: b.running ? null : b.run,
                            icon: const Icon(Icons.backup),
                            label: const Text('Şimdi yedekle'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: widget.onShowTransfers,
                          child: const Text('Aktarımlar'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text('Albümler', style: theme.textTheme.titleSmall),
              ),
              if (_albumsLoading)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_albums == null)
                const ListTile(
                  title: Text('Albümleri görmek için izin gerekli'),
                )
              else
                for (final (album, count) in _albums!)
                  CheckboxListTile(
                    title: Text(album.name),
                    subtitle: Text('$count dosya'),
                    value: !b.excludedAlbums.contains(album.id),
                    onChanged: (v) => b.setAlbumIncluded(album.id, v ?? true),
                  ),
              const SizedBox(height: 24),
            ],
          ),
        );
      },
    );
  }
}
