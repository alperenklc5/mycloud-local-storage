import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../api/client.dart';
import '../media/media.dart';
import '../media/remote_image.dart';
import '../util/format.dart';

/// Full-screen viewer for the photos and videos of one folder.
/// Swipe or use ←/→ to move, pinch / scroll-wheel to zoom, Esc to close.
class MediaViewer extends StatefulWidget {
  final ApiClient api;
  final ThumbCache cache;
  final List<Entry> items;
  final int initialIndex;
  final void Function(Entry) onDownload;

  const MediaViewer({
    super.key,
    required this.api,
    required this.cache,
    required this.items,
    required this.initialIndex,
    required this.onDownload,
  });

  @override
  State<MediaViewer> createState() => _MediaViewerState();
}

class _MediaViewerState extends State<MediaViewer> {
  late final PageController _pages = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;
  bool _zoomed = false;
  bool _chrome = true;
  final _focus = FocusNode();

  Entry get _current => widget.items[_index];

  void _go(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= widget.items.length) return;
    _pages.animateToPage(
      next,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  @override
  void dispose() {
    _pages.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final e = _current;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _go(1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _go(-1),
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            children: [
              PageView.builder(
                controller: _pages,
                physics: _zoomed
                    ? const NeverScrollableScrollPhysics()
                    : const PageScrollPhysics(),
                itemCount: widget.items.length,
                onPageChanged: (i) => setState(() {
                  _index = i;
                  _zoomed = false;
                }),
                itemBuilder: (context, i) {
                  final item = widget.items[i];
                  return mediaKindOf(item.name) == MediaKind.video
                      ? _VideoPage(
                          key: ValueKey(item.path),
                          api: widget.api,
                          cache: widget.cache,
                          entry: item,
                          active: i == _index,
                        )
                      : _PhotoPage(
                          key: ValueKey(item.path),
                          entry: item,
                          cache: widget.cache,
                          onTap: () => setState(() => _chrome = !_chrome),
                          onZoomChanged: (z) {
                            if (z != _zoomed) setState(() => _zoomed = z);
                          },
                        );
                },
              ),
              // Top bar
              AnimatedOpacity(
                opacity: _chrome ? 1 : 0,
                duration: const Duration(milliseconds: 150),
                child: IgnorePointer(
                  ignoring: !_chrome,
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black87, Colors.transparent],
                      ),
                    ),
                    child: SafeArea(
                      bottom: false,
                      child: Row(
                        children: [
                          IconButton(
                            color: Colors.white,
                            tooltip: 'Kapat (Esc)',
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  e.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                  ),
                                ),
                                Text(
                                  '${_index + 1} / ${widget.items.length} · '
                                  '${formatBytes(e.size)} · ${formatDate(e.modTime)}',
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            color: Colors.white,
                            tooltip: 'Orijinali indir',
                            icon: const Icon(Icons.download),
                            onPressed: () => widget.onDownload(e),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              // Side arrows for mouse users
              if (_chrome && _index > 0)
                _Arrow(left: true, onTap: () => _go(-1)),
              if (_chrome && _index < widget.items.length - 1)
                _Arrow(left: false, onTap: () => _go(1)),
            ],
          ),
        ),
      ),
    );
  }
}

class _Arrow extends StatelessWidget {
  final bool left;
  final VoidCallback onTap;
  const _Arrow({required this.left, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: left ? Alignment.centerLeft : Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: IconButton.filledTonal(
          style: IconButton.styleFrom(
            backgroundColor: Colors.black45,
            foregroundColor: Colors.white,
          ),
          icon: Icon(left ? Icons.chevron_left : Icons.chevron_right),
          onPressed: onTap,
        ),
      ),
    );
  }
}

class _PhotoPage extends StatefulWidget {
  final Entry entry;
  final ThumbCache cache;
  final VoidCallback onTap;
  final ValueChanged<bool> onZoomChanged;

  const _PhotoPage({
    super.key,
    required this.entry,
    required this.cache,
    required this.onTap,
    required this.onZoomChanged,
  });

  @override
  State<_PhotoPage> createState() => _PhotoPageState();
}

class _PhotoPageState extends State<_PhotoPage> {
  final _tc = TransformationController();

  @override
  void initState() {
    super.initState();
    _tc.addListener(() {
      widget.onZoomChanged(_tc.value.getMaxScaleOnAxis() > 1.01);
    });
  }

  @override
  void dispose() {
    _tc.dispose();
    super.dispose();
  }

  TapDownDetails? _lastDown;

  /// Double tap: zoom 2.5× around the tapped point, or back to fit.
  void _toggleZoom() {
    if (_tc.value.getMaxScaleOnAxis() > 1.01) {
      _tc.value = Matrix4.identity();
      return;
    }
    final p = _lastDown?.localPosition ?? Offset.zero;
    const s = 2.5;
    _tc.value = Matrix4.identity()
      ..translateByDouble(-p.dx * (s - 1), -p.dy * (s - 1), 0, 1)
      ..scaleByDouble(s, s, 1, 1);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      onDoubleTapDown: (d) => _lastDown = d,
      onDoubleTap: _toggleZoom,
      child: InteractiveViewer(
        transformationController: _tc,
        minScale: 1,
        maxScale: 6,
        child: SizedBox.expand(
          child: RemoteImage(
            entry: widget.entry,
            cache: widget.cache,
            preview: true,
            fit: BoxFit.contain,
            fallback: const Center(
              child: Text(
                'Önizleme oluşturulamadı',
                style: TextStyle(color: Colors.white70),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Streams the original file with Range requests: playback starts after a
/// few seconds of data, and seeking jumps without downloading the rest.
class _VideoPage extends StatefulWidget {
  final ApiClient api;
  final ThumbCache cache;
  final Entry entry;
  final bool active;

  const _VideoPage({
    super.key,
    required this.api,
    required this.cache,
    required this.entry,
    required this.active,
  });

  @override
  State<_VideoPage> createState() => _VideoPageState();
}

class _VideoPageState extends State<_VideoPage> {
  Player? _player;
  VideoController? _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.active) _start();
  }

  @override
  void didUpdateWidget(_VideoPage old) {
    super.didUpdateWidget(old);
    if (widget.active && _player == null) {
      _start();
    } else if (!widget.active && _player != null) {
      _player!.pause(); // stop the sound when swiping away
    }
  }

  void _start() {
    final player = Player();
    _player = player;
    _controller = VideoController(player);
    player.stream.error.listen((e) {
      if (mounted) setState(() => _error = e);
    });
    player.open(
      Media(
        widget.api.downloadUri(widget.entry.path, inline: true).toString(),
        httpHeaders: widget.api.authHeaders,
      ),
    );
    setState(() {});
  }

  @override
  void dispose() {
    _player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    if (c == null) {
      // Not the visible page yet: show the poster frame only.
      return Stack(
        fit: StackFit.expand,
        children: [
          RemoteImage(
            entry: widget.entry,
            cache: widget.cache,
            fit: BoxFit.contain,
          ),
          const Center(
            child: Icon(
              Icons.play_circle_fill,
              size: 72,
              color: Colors.white70,
            ),
          ),
        ],
      );
    }
    return Stack(
      children: [
        // Keep the seek bar above Android's navigation bar (apps draw
        // edge-to-edge by default on Android 15+).
        SafeArea(
          child: Video(controller: c, controls: AdaptiveVideoControls),
        ),
        if (_error != null)
          Center(
            child: Container(
              padding: const EdgeInsets.all(12),
              color: Colors.black87,
              child: Text(
                'Video oynatılamadı: $_error',
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
      ],
    );
  }
}
