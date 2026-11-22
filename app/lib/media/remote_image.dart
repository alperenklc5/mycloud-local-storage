import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../api/client.dart';
import 'media.dart';

/// Shows a server preview of [entry]. With [preview] it first shows the
/// small grid thumbnail (usually cached already) and swaps in the large
/// preview when it arrives, so the viewer never shows an empty screen.
class RemoteImage extends StatefulWidget {
  final Entry entry;
  final ThumbCache cache;
  final bool preview;
  final BoxFit fit;
  final Widget? fallback;

  const RemoteImage({
    super.key,
    required this.entry,
    required this.cache,
    this.preview = false,
    this.fit = BoxFit.cover,
    this.fallback,
  });

  @override
  State<RemoteImage> createState() => _RemoteImageState();
}

class _RemoteImageState extends State<RemoteImage> {
  File? _small;
  File? _large;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(RemoteImage old) {
    super.didUpdateWidget(old);
    if (old.entry.path != widget.entry.path ||
        old.entry.modTime != widget.entry.modTime) {
      _small = _large = null;
      _failed = false;
      _load();
    }
  }

  Future<void> _load() async {
    final e = widget.entry;
    final c = widget.cache;
    _small = c.cached(e);
    if (widget.preview) _large = c.cached(e, preview: true);
    if (_large != null) return;

    try {
      if (_small == null) {
        final f = await c.get(e);
        if (!mounted || e != widget.entry) return;
        setState(() {
          _small = f;
          _failed = f == null;
        });
        if (f == null) return;
      }
      if (widget.preview) {
        final f = await c.get(e, preview: true);
        if (!mounted || e != widget.entry) return;
        setState(() => _large = f);
      }
    } catch (_) {
      if (mounted) setState(() => _failed = _small == null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final file = _large ?? _small;
    if (file == null) {
      return _failed
          ? (widget.fallback ?? const SizedBox.shrink())
          : const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.file(
          file,
          key: ValueKey(file.path),
          fit: widget.fit,
          gaplessPlayback: true,
          // Decode grid tiles at their display size to save memory.
          cacheWidth: _large == null && !widget.preview
              ? (240 * dpr).round()
              : null,
          errorBuilder: (_, _, _) => widget.fallback ?? const SizedBox.shrink(),
        ),
        if (widget.preview && _large == null && _small != null)
          const Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
      ],
    );
  }
}
