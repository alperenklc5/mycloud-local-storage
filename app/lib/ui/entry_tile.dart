import 'package:material_ui/material_ui.dart';

import '../api/client.dart';
import '../media/media.dart';
import '../media/remote_image.dart';
import '../util/format.dart';

/// Callbacks shared by grid and list tiles.
class TileActions {
  final void Function(Entry) onTap;
  final void Function(Entry) onToggleSelect;
  final void Function(Entry, Offset) onContextMenu;
  const TileActions({
    required this.onTap,
    required this.onToggleSelect,
    required this.onContextMenu,
  });
}

IconData iconForName(String name) {
  final ext = name.split('.').last.toLowerCase();
  return switch (ext) {
    'jpg' || 'jpeg' || 'png' || 'gif' || 'webp' || 'heic' => Icons.image,
    'mp4' || 'mov' || 'mkv' || 'avi' || 'webm' => Icons.movie,
    'mp3' || 'wav' || 'flac' || 'm4a' || 'ogg' => Icons.audiotrack,
    'pdf' => Icons.picture_as_pdf,
    'zip' || 'rar' || '7z' || 'tar' || 'gz' => Icons.archive,
    'txt' || 'md' || 'doc' || 'docx' || 'odt' => Icons.description,
    _ => Icons.insert_drive_file,
  };
}

/// Thumbnail for photos/videos, an icon for everything else.
Widget entryPreview(Entry e, ThumbCache thumbs, double iconSize) {
  final icon = Center(
    child: Icon(
      e.isDir ? Icons.folder : iconForName(e.name),
      size: iconSize,
      color: e.isDir ? Colors.amber.shade700 : null,
    ),
  );
  if (e.isDir || mediaKindOf(e.name) == MediaKind.none) return icon;
  return RemoteImage(
    key: ValueKey('${e.path}|${e.modTime}'),
    entry: e,
    cache: thumbs,
    fallback: icon,
  );
}

/// Round check mark shown on hover, while selecting, or when selected.
class _SelectDot extends StatelessWidget {
  final bool selected;
  final VoidCallback onTap;
  const _SelectDot({required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected ? scheme.primary : Colors.black38,
          border: Border.all(color: Colors.white, width: 2),
        ),
        child: selected
            ? Icon(Icons.check, size: 16, color: scheme.onPrimary)
            : null,
      ),
    );
  }
}

class GridTileView extends StatefulWidget {
  final Entry entry;
  final ThumbCache thumbs;
  final bool selected;
  final bool selecting;
  final bool cut;
  final TileActions actions;

  const GridTileView({
    super.key,
    required this.entry,
    required this.thumbs,
    required this.selected,
    required this.selecting,
    required this.cut,
    required this.actions,
  });

  @override
  State<GridTileView> createState() => _GridTileViewState();
}

class _GridTileViewState extends State<GridTileView> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final e = widget.entry;
    final a = widget.actions;
    final scheme = Theme.of(context).colorScheme;
    final kind = e.isDir ? MediaKind.none : mediaKindOf(e.name);
    final showName = kind == MediaKind.none;

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onSecondaryTapUp: (d) => a.onContextMenu(e, d.globalPosition),
        onLongPress: () => a.onToggleSelect(e),
        child: Opacity(
          opacity: (e.hidden || widget.cut) ? 0.5 : 1,
          child: Material(
            color: widget.selected
                ? scheme.primaryContainer
                : scheme.surfaceContainerHighest,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: widget.selected
                  ? BorderSide(color: scheme.primary, width: 3)
                  : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => a.onTap(e),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Padding(
                    padding: EdgeInsets.only(bottom: showName ? 28 : 0),
                    child: entryPreview(e, widget.thumbs, 48),
                  ),
                  if (kind == MediaKind.video)
                    const Center(
                      child: Icon(
                        Icons.play_circle_fill,
                        size: 40,
                        color: Colors.white,
                      ),
                    ),
                  if (showName)
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                        child: Text(
                          e.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ),
                  if (e.hidden)
                    const Positioned(
                      right: 6,
                      bottom: 6,
                      child: Icon(Icons.visibility_off, size: 16),
                    ),
                  if (_hover || widget.selecting || widget.selected)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: _SelectDot(
                        selected: widget.selected,
                        onTap: () => a.onToggleSelect(e),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ListTileView extends StatelessWidget {
  final Entry entry;
  final ThumbCache thumbs;
  final bool selected;
  final bool selecting;
  final bool cut;
  final TileActions actions;

  const ListTileView({
    super.key,
    required this.entry,
    required this.thumbs,
    required this.selected,
    required this.selecting,
    required this.cut,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    final e = entry;
    return GestureDetector(
      onSecondaryTapUp: (d) => actions.onContextMenu(e, d.globalPosition),
      child: Opacity(
        opacity: (e.hidden || cut) ? 0.5 : 1,
        child: ListTile(
          selected: selected,
          selectedTileColor: Theme.of(context).colorScheme.primaryContainer
              .withValues(alpha: 0.6),
          leading: SizedBox(
            width: 44,
            height: 44,
            child: selecting || selected
                ? Center(
                    child: _SelectDot(
                      selected: selected,
                      onTap: () => actions.onToggleSelect(e),
                    ),
                  )
                : ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: entryPreview(e, thumbs, 28),
                  ),
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(e.displayName, overflow: TextOverflow.ellipsis),
              ),
              if (e.hidden) ...[
                const SizedBox(width: 6),
                const Icon(Icons.visibility_off, size: 16),
              ],
            ],
          ),
          subtitle: Text(
            e.isDir
                ? formatDate(e.modTime)
                : '${formatBytes(e.size)} · ${formatDate(e.modTime)}',
          ),
          onTap: () => actions.onTap(e),
          onLongPress: () => actions.onToggleSelect(e),
          trailing: IconButton(
            icon: const Icon(Icons.more_vert),
            onPressed: () {
              final box = context.findRenderObject() as RenderBox;
              final pos = box.localToGlobal(
                Offset(box.size.width - 24, box.size.height / 2),
              );
              actions.onContextMenu(e, pos);
            },
          ),
        ),
      ),
    );
  }
}
