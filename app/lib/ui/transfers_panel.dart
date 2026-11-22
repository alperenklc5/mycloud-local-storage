import 'package:material_ui/material_ui.dart';

import '../transfers/transfer.dart';
import '../transfers/transfer_manager.dart';
import '../util/format.dart';

/// All uploads and downloads in one place, replacing per-file notifications.
class TransfersPanel extends StatelessWidget {
  final TransferManager manager;
  final VoidCallback? onClose;

  const TransfersPanel({super.key, required this.manager, this.onClose});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) {
        final active = manager.active;
        final finished = manager.finished;
        return DefaultTabController(
          length: 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Header(manager: manager, onClose: onClose),
              TabBar(
                tabs: [
                  Tab(text: 'Aktif (${active.length})'),
                  Tab(text: 'Tamamlanan (${finished.length})'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    _TransferList(
                      manager: manager,
                      items: active,
                      empty: 'Devam eden aktarım yok',
                    ),
                    _TransferList(
                      manager: manager,
                      items: finished,
                      empty: 'Henüz tamamlanan aktarım yok',
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  final TransferManager manager;
  final VoidCallback? onClose;
  const _Header({required this.manager, this.onClose});

  @override
  Widget build(BuildContext context) {
    final s = manager.summary;
    final theme = Theme.of(context);
    final parts = <String>[
      if (s.running > 0) '${s.running} aktarılıyor',
      if (s.queued > 0) '${s.queued} sırada',
      if (s.paused > 0) '${s.paused} duraklatıldı',
      if (s.failed > 0) '${s.failed} hatalı',
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text('Aktarımlar', style: theme.textTheme.titleMedium),
              const Spacer(),
              if (s.running + s.queued > 0)
                IconButton(
                  tooltip: 'Tümünü duraklat',
                  icon: const Icon(Icons.pause_circle_outline),
                  onPressed: manager.pauseAll,
                ),
              if (s.paused + s.failed > 0)
                IconButton(
                  tooltip: 'Tümünü sürdür',
                  icon: const Icon(Icons.play_circle_outline),
                  onPressed: manager.resumeAll,
                ),
              if (s.done > 0)
                IconButton(
                  tooltip: 'Tamamlananları temizle',
                  icon: const Icon(Icons.cleaning_services_outlined),
                  onPressed: manager.clearFinished,
                ),
              if (onClose != null)
                IconButton(
                  tooltip: 'Kapat',
                  icon: const Icon(Icons.close),
                  onPressed: onClose,
                ),
            ],
          ),
          if (s.active > 0) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(value: s.progress),
            const SizedBox(height: 6),
            Text(
              [
                '${formatBytes(s.transferredBytes)} / ${formatBytes(s.totalBytes)}',
                if (s.speed > 0) formatSpeed(s.speed),
                if (s.eta != null) '${formatEta(s.eta!)} kaldı',
              ].join(' · '),
              style: theme.textTheme.bodySmall,
            ),
            if (parts.isNotEmpty)
              Text(parts.join(', '), style: theme.textTheme.bodySmall),
          ],
        ],
      ),
    );
  }
}

class _TransferList extends StatelessWidget {
  final TransferManager manager;
  final List<Transfer> items;
  final String empty;
  const _TransferList({
    required this.manager,
    required this.items,
    required this.empty,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return Center(
        child: Text(empty, style: Theme.of(context).textTheme.bodyMedium),
      );
    }
    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) =>
          TransferTile(manager: manager, transfer: items[i]),
    );
  }
}

class TransferTile extends StatelessWidget {
  final TransferManager manager;
  final Transfer transfer;
  const TransferTile({
    super.key,
    required this.manager,
    required this.transfer,
  });

  @override
  Widget build(BuildContext context) {
    final t = transfer;
    final theme = Theme.of(context);
    final isUp = t.kind == TransferKind.upload;

    final (String statusText, Color? statusColor) = switch (t.status) {
      TransferStatus.running => (
        [
          '${formatBytes(t.transferred)} / ${formatBytes(t.size)}',
          if (t.speed > 0) formatSpeed(t.speed),
          if (t.eta != null) '${formatEta(t.eta!)} kaldı',
        ].join(' · '),
        null,
      ),
      TransferStatus.queued => ('Sırada bekliyor', null),
      TransferStatus.paused when t.error != null => (
        '${t.error} (${formatBytes(t.transferred)} / ${formatBytes(t.size)})',
        theme.colorScheme.tertiary,
      ),
      TransferStatus.paused => (
        'Duraklatıldı · ${formatBytes(t.transferred)} / ${formatBytes(t.size)}',
        null,
      ),
      TransferStatus.failed => (t.error ?? 'Hata', theme.colorScheme.error),
      TransferStatus.done => (
        '${formatBytes(t.size)} · ${isUp ? t.remotePath : t.localPath}',
        null,
      ),
      TransferStatus.canceled => ('İptal edildi', null),
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
      child: Row(
        children: [
          Icon(
            t.status == TransferStatus.done
                ? Icons.check_circle
                : isUp
                ? Icons.upload
                : Icons.download,
            color: t.status == TransferStatus.done
                ? Colors.green
                : theme.colorScheme.primary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                if (t.status != TransferStatus.done) ...[
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: t.status == TransferStatus.queued
                        ? null
                        : t.progress,
                  ),
                ],
                const SizedBox(height: 4),
                Text(
                  statusText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: statusColor,
                  ),
                ),
              ],
            ),
          ),
          ..._actions(),
        ],
      ),
    );
  }

  List<Widget> _actions() {
    final t = transfer;
    final id = t.id;
    return switch (t.status) {
      TransferStatus.running || TransferStatus.queued => [
        IconButton(
          tooltip: 'Duraklat',
          icon: const Icon(Icons.pause),
          onPressed: () => manager.pause(id),
        ),
        IconButton(
          tooltip: 'İptal',
          icon: const Icon(Icons.close),
          onPressed: () => manager.cancel(id),
        ),
      ],
      TransferStatus.paused || TransferStatus.failed => [
        IconButton(
          tooltip: t.status == TransferStatus.failed
              ? 'Yeniden dene'
              : 'Sürdür',
          icon: Icon(
            t.status == TransferStatus.failed
                ? Icons.refresh
                : Icons.play_arrow,
          ),
          onPressed: () => manager.resume(id),
        ),
        IconButton(
          tooltip: 'İptal',
          icon: const Icon(Icons.close),
          onPressed: () => manager.cancel(id),
        ),
      ],
      _ => const [],
    };
  }
}

/// Compact summary for the app bar: icon with a ring showing overall progress.
class TransfersButton extends StatelessWidget {
  final TransferManager manager;
  final VoidCallback onPressed;
  const TransfersButton({
    super.key,
    required this.manager,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) {
        final s = manager.summary;
        final busy = s.running + s.queued > 0;
        return IconButton(
          tooltip: 'Aktarımlar',
          onPressed: onPressed,
          icon: Badge(
            isLabelVisible: s.active > 0,
            label: Text('${s.active}'),
            backgroundColor: s.failed > 0
                ? Theme.of(context).colorScheme.error
                : null,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (busy)
                  SizedBox(
                    width: 30,
                    height: 30,
                    child: CircularProgressIndicator(
                      value: s.progress,
                      strokeWidth: 2.5,
                    ),
                  ),
                const Icon(Icons.swap_vert),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// One-line bar shown at the bottom on narrow screens while work is active.
class TransfersBar extends StatelessWidget {
  final TransferManager manager;
  final VoidCallback onTap;
  const TransfersBar({super.key, required this.manager, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: manager,
      builder: (context, _) {
        final s = manager.summary;
        if (s.active == 0) return const SizedBox.shrink();
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: InkWell(
            onTap: onTap,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      [
                        '${s.running + s.queued} dosya aktarılıyor',
                        '%${(s.progress * 100).toStringAsFixed(0)}',
                        if (s.eta != null) '${formatEta(s.eta!)} kaldı',
                        if (s.failed > 0) '${s.failed} hatalı',
                      ].join(' · '),
                    ),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(value: s.progress),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
