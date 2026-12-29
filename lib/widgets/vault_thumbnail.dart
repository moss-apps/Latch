import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/vaulted_file.dart';
import '../providers/vault_providers.dart';
import '../themes/app_colors.dart';

/// Lazy, privacy-aware thumbnail shared by encrypted media and unencrypted
/// videos. Only requests/decrypts bytes once the tile intersects the viewport
/// and its visibility setting allows thumbnails.
class VaultThumbnail extends ConsumerStatefulWidget {
  final VaultedFile file;

  const VaultThumbnail({super.key, required this.file});

  @override
  ConsumerState<VaultThumbnail> createState() => _VaultThumbnailState();
}

class _VaultThumbnailState extends ConsumerState<VaultThumbnail> {
  Future<Uint8List?>? _future;
  ScrollableState? _scrollable;
  ScrollPosition? _scrollPosition;
  Size _screenSize = Size.zero;
  bool _isVisible = false;
  bool _visibilityCheckScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scrollable = Scrollable.maybeOf(context);
    if (!identical(_scrollable, scrollable)) {
      _scrollPosition?.removeListener(_scheduleVisibilityCheck);
      _scrollable = scrollable;
      _scrollPosition = scrollable?.position;
      _scrollPosition?.addListener(_scheduleVisibilityCheck);
    }
    _screenSize = MediaQuery.maybeSizeOf(context) ?? Size.zero;
    _scheduleVisibilityCheck();
  }

  @override
  void didUpdateWidget(covariant VaultThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.id != widget.file.id ||
        oldWidget.file.isEncrypted != widget.file.isEncrypted) {
      _future = null;
    }
  }

  @override
  void dispose() {
    _scrollPosition?.removeListener(_scheduleVisibilityCheck);
    super.dispose();
  }

  void _scheduleVisibilityCheck() {
    if (_visibilityCheckScheduled) return;
    _visibilityCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _visibilityCheckScheduled = false;
      _updateVisibility();
    });
  }

  void _updateVisibility() {
    if (!mounted) return;
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox ||
        !renderObject.attached ||
        !renderObject.hasSize) {
      return;
    }
    var visible = renderObject.localToGlobal(Offset.zero) & renderObject.size;
    if (_screenSize.width > 0 && _screenSize.height > 0) {
      visible = visible.intersect(Offset.zero & _screenSize);
    }
    final scrollBox = _scrollable?.context.findRenderObject();
    if (scrollBox is RenderBox && scrollBox.attached && scrollBox.hasSize) {
      visible = visible.intersect(
        scrollBox.localToGlobal(Offset.zero) & scrollBox.size,
      );
    }
    final isVisible = visible.width > 0 && visible.height > 0;
    if (isVisible != _isVisible && mounted) {
      setState(() => _isVisible = isVisible);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(vaultSettingsProvider);

    // Wait for the persisted setting before decrypting anything, otherwise a
    // hidden thumbnail would still be decrypted on first build.
    if (settings.isLoading && !settings.hasValue) {
      return const _ThumbLoading();
    }
    final hidden = widget.file.isEncrypted
        ? (settings.value?.hideEncryptedThumbnails ?? false)
        : (settings.value?.hideUnencryptedThumbnails ?? false);
    if (hidden) {
      return _ThumbPlaceholder(type: widget.file.type);
    }

    // Grid/list children can be built while still in the cache extent. Only
    // decrypt/extract thumbnails once the item actually intersects the viewport.
    if (!_isVisible) {
      return _ThumbPlaceholder(type: widget.file.type);
    }

    _future ??= ref.read(vaultServiceProvider).getThumbnailBytes(widget.file);

    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const _ThumbLoading();
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return _ThumbPlaceholder(type: widget.file.type);
        }
        final image = Image.memory(
          bytes,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded || frame != null) return child;
            return const _ThumbLoading();
          },
          errorBuilder: (context, error, stackTrace) {
            debugPrint(
                'VaultThumbnail decode error: ${widget.file.originalName} - $error');
            return _ThumbPlaceholder(type: widget.file.type);
          },
        );
        if (!widget.file.isVideo) return image;
        return Stack(
          fit: StackFit.expand,
          children: [
            image,
            const IgnorePointer(child: _VideoPlayOverlay()),
          ],
        );
      },
    );
  }
}

class _VideoPlayOverlay extends StatelessWidget {
  const _VideoPlayOverlay();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.42),
          shape: BoxShape.circle,
        ),
        child: const Icon(
          Icons.play_arrow_rounded,
          size: 22,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _ThumbLoading extends StatelessWidget {
  const _ThumbLoading();
  @override
  Widget build(BuildContext context) {
    return ColoredBox(color: context.backgroundSecondary);
  }
}

class _ThumbPlaceholder extends StatelessWidget {
  final VaultedFileType type;
  const _ThumbPlaceholder({required this.type});

  @override
  Widget build(BuildContext context) {
    IconData icon;
    Color color;
    switch (type) {
      case VaultedFileType.image:
        icon = Icons.image;
        color = Colors.blueGrey;
        break;
      case VaultedFileType.video:
        icon = Icons.play_circle_outline;
        color = Colors.red;
        break;
      case VaultedFileType.song:
        icon = Icons.music_note;
        color = Colors.purple;
        break;
      case VaultedFileType.document:
        icon = Icons.description;
        color = Colors.amber;
        break;
      case VaultedFileType.other:
        icon = Icons.insert_drive_file;
        color = Colors.grey;
        break;
    }
    return Container(
      color: Colors.grey.shade100,
      child: Center(child: Icon(icon, color: color)),
    );
  }
}
