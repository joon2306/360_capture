import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../models/gallery.dart';
import '../models/video_item.dart';
import '../services/app_services.dart';
import '../services/video_pipeline.dart';
import '../ui/style.dart';
import '../ui/video_thumbnail.dart';

/// The video viewer (v2 section 5.3). It plays the final video full screen
/// with its overlay and music, looping, and shows the status and actions.
///
/// In [review] mode it opens straight after a recording (PV-1). Swiping is off
/// and Back returns to the Launch event screen (PV-4).
class VideoViewerScreen extends StatefulWidget {
  const VideoViewerScreen({
    super.key,
    required this.eventId,
    required this.initialMediaId,
    this.review = false,
  });

  final String eventId;
  final String initialMediaId;
  final bool review;

  @override
  State<VideoViewerScreen> createState() => _VideoViewerScreenState();
}

class _VideoViewerScreenState extends State<VideoViewerScreen> {
  final _services = AppServices.instance;
  late String _current = widget.initialMediaId;
  late final PageController _pages = PageController(initialPage: _initialIndex());
  static const _photosAccess = 'Allow full Photos access to delete or play this video.';
  bool _muted = false;
  bool _busy = false;
  final Map<String, Future<String?>> _sources = {};

  List<VideoItem> _list() => eventVideos(_services.uploads.items, widget.eventId);

  int _initialIndex() {
    final index = _list().indexWhere((i) => i.mediaId == widget.initialMediaId);
    return index < 0 ? 0 : index;
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Where the video plays from: the app's copy while it exists, otherwise the
  /// Photos asset (GAL-11). Null when neither exists.
  String _sourceKey(VideoItem item) =>
      '${item.mediaId}|${item.finalPath}|${item.photosAssetId}';

  Future<String?> _sourceFor(VideoItem item) =>
      _sources.putIfAbsent(_sourceKey(item), () async {
        final path = item.finalPath;
        if (path != null && await File(path).exists()) return path;
        final id = item.photosAssetId;
        if (id == null) return null;
        return _services.native.photosPlaybackPath(id);
      });

  bool _photosAccessDenied(Object? error) =>
      error is PlatformException && error.code == 'photos_no_access';

  Future<void> _retryUpload(VideoItem item) async {
    await _services.uploads.retry(item.mediaId);
    _snack('Queued for upload again');
  }

  Future<void> _retryPhotos(VideoItem item) async {
    setState(() => _busy = true);
    try {
      final saved = await saveItemToGallery(item: item, native: _services.native);
      await _services.uploads.patch(
        item.mediaId,
        (current) => current.copyWith(
          savedToGallery: saved.savedToGallery,
          photosAssetId: saved.photosAssetId,
          clearRaw: saved.rawPath == null,
        ),
      );
      _snack(saved.savedToGallery ? 'Saved to Photos' : 'Still not in Photos – check Photos access');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _retryRender(VideoItem item) async {
    setState(() => _busy = true);
    try {
      var built = await renderItem(item: item, store: _services.store, native: _services.native);
      if (built.rendered) {
        built = await saveItemToGallery(item: built, native: _services.native);
      }
      await _services.uploads.patch(
        item.mediaId,
        (current) => current.copyWith(
          finalPath: built.finalPath,
          thumbPath: built.thumbPath,
          renderFailed: built.renderFailed,
          lengthSeconds: built.lengthSeconds,
          savedToGallery: built.savedToGallery,
          photosAssetId: built.photosAssetId,
          clearRaw: built.rawPath == null,
        ),
      );
      _snack(built.rendered ? 'Video built' : 'The video still could not be built');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Removes a bad take (PV-6). iOS asks the operator to confirm the Photos
  /// removal, and a declined removal keeps the video.
  Future<void> _delete(VideoItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete video #${item.number}?'),
        content: const Text(
          'It is removed from Photos and from the upload queue. Videos already on the server are not deleted.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    final id = item.photosAssetId;
    if (id != null) {
      var removed = false;
      try {
        removed = await _services.native.deleteFromPhotos(id);
      } on PlatformException catch (error) {
        if (_photosAccessDenied(error)) {
          _snack(_photosAccess);
          return;
        }
      } on Object {
        // Keep the queue entry when Photos could not confirm deletion.
      }
      if (!removed) {
        _snack('Photos did not remove it. Nothing was deleted.');
        return;
      }
    }
    await _services.uploads.remove(item.mediaId);
    for (final path in [item.finalPath, item.rawPath, item.thumbPath]) {
      if (path == null) continue;
      try {
        await File(path).delete();
      } on FileSystemException {
        // Already gone.
      }
    }
    _snack('Deleted. If it was already uploaded, remove it in the Reader app.');
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _removeFromList(VideoItem item) async {
    await _services.uploads.remove(item.mediaId);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _services.uploads,
      builder: (context, _) {
        final list = _list();
        if (list.isEmpty) {
          return Scaffold(
            appBar: AppBar(title: const Text('Video')),
            body: const Center(child: Text('This video is no longer here.')),
          );
        }
        var index = list.indexWhere((i) => i.mediaId == _current);
        if (index < 0) {
          index = 0;
          _current = list.first.mediaId;
        }
        final item = list[index];

        return Scaffold(
          backgroundColor: ink,
          appBar: AppBar(
            backgroundColor: ink,
            foregroundColor: Colors.white,
            title: Text(
              widget.review ? 'Review · Video #${item.number}' : 'Video #${item.number}',
            ),
            actions: [
              IconButton(
                tooltip: _muted ? 'Unmute' : 'Mute',
                onPressed: () => setState(() => _muted = !_muted),
                icon: Icon(_muted ? Icons.volume_off : Icons.volume_up),
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Column(
              children: [
                Expanded(
                  child: PageView.builder(
                    controller: _pages,
                    physics: widget.review ? const NeverScrollableScrollPhysics() : null,
                    itemCount: list.length,
                    onPageChanged: (page) => setState(() => _current = list[page].mediaId),
                    itemBuilder: (context, page) => _page(list[page], list[page].mediaId == _current),
                  ),
                ),
                _InfoPanel(
                  item: item,
                  busy: _busy,
                  onRetryUpload: () => _retryUpload(item),
                  onRetryPhotos: () => _retryPhotos(item),
                  onRetryRender: () => _retryRender(item),
                  onDelete: () => _delete(item),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _page(VideoItem item, bool active) {
    if (!item.built && !item.renderFailed) {
      return const Center(child: CircularProgressIndicator(color: lime));
    }
    if (item.renderFailed) {
      return _Unbuilt(item: item);
    }
    return Center(
      child: AspectRatio(
        aspectRatio: 9 / 16,
        child: FutureBuilder<String?>(
          future: _sourceFor(item),
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator(color: lime));
            }
            if (snapshot.hasError) {
              return _PlaybackNotice(
                message: _photosAccessDenied(snapshot.error)
                    ? _photosAccess
                    : 'This video could not be loaded from Photos.',
                action: 'Try again',
                onPressed: () => setState(() => _sources.remove(_sourceKey(item))),
              );
            }
            final path = snapshot.data;
            if (path == null) {
              return _PlaybackNotice(
                message: 'This video is no longer in Photos',
                action: 'Remove from list',
                onPressed: () => _removeFromList(item),
              );
            }
            return _Player(
              key: ValueKey((path, _sources[_sourceKey(item)])),
              path: path,
              active: active,
              muted: _muted,
              onRetry: () => setState(() => _sources.remove(_sourceKey(item))),
            );
          },
        ),
      ),
    );
  }
}

/// A video that could not be built: the raw clip's first frame and the message
/// (PV-5).
class _Unbuilt extends StatelessWidget {
  const _Unbuilt({required this.item});

  final VideoItem item;

  @override
  Widget build(BuildContext context) => Center(
        child: AspectRatio(
          aspectRatio: 9 / 16,
          child: Stack(
            fit: StackFit.expand,
            children: [
              VideoThumbnail(path: item.thumbPath ?? item.rawPath),
              Container(color: Colors.black45),
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Video #${item.number} could not be finished – raw clip kept',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
}

class _PlaybackNotice extends StatelessWidget {
  const _PlaybackNotice({
    required this.message,
    required this.action,
    required this.onPressed,
  });

  final String message;
  final String action;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Container(
        color: panel,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 16),
            OutlinedButton(onPressed: onPressed, child: Text(action)),
          ],
        ),
      );
}

/// Plays one video, looping (GAL-7). Tapping the picture toggles play.
class _Player extends StatefulWidget {
  const _Player({
    super.key,
    required this.path,
    required this.active,
    required this.muted,
    required this.onRetry,
  });

  final String path;
  final bool active;
  final bool muted;
  final VoidCallback onRetry;

  @override
  State<_Player> createState() => _PlayerState();
}

class _PlayerState extends State<_Player> {
  late final VideoPlayerController _c = VideoPlayerController.file(File(widget.path));
  bool _ready = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(_tick);
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      await _c.initialize();
      if (!mounted) return;
      await _c.setLooping(true);
      if (!mounted) return;
      await _c.setVolume(widget.muted ? 0 : 1);
      if (!mounted) return;
      setState(() => _ready = true);
      if (widget.active) await _c.play();
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void didUpdateWidget(covariant _Player old) {
    super.didUpdateWidget(old);
    if (old.active != widget.active && _ready) {
      widget.active ? _c.play() : _c.pause();
    }
    if (old.muted != widget.muted) {
      _c.setVolume(widget.muted ? 0 : 1);
    }
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _c.removeListener(_tick);
    _c.dispose();
    super.dispose();
  }

  String _time(Duration d) {
    final total = d.inSeconds;
    return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    if (_failed || _c.value.hasError) {
      return _PlaybackNotice(
        message: 'This video could not be played.',
        action: 'Try again',
        onPressed: widget.onRetry,
      );
    }
    if (!_ready) return const Center(child: CircularProgressIndicator(color: lime));
    final playing = _c.value.isPlaying;
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          onTap: () => playing ? _c.pause() : _c.play(),
          child: FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              width: _c.value.size.width,
              height: _c.value.size.height,
              child: VideoPlayer(_c),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Container(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            color: Colors.black54,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                VideoProgressIndicator(
                  _c,
                  allowScrubbing: true,
                  colors: const VideoProgressColors(
                    playedColor: lime,
                    bufferedColor: Colors.white24,
                    backgroundColor: Colors.white12,
                  ),
                ),
                Row(children: [
                  IconButton(
                    onPressed: () => playing ? _c.pause() : _c.play(),
                    icon: Icon(playing ? Icons.pause : Icons.play_arrow, color: Colors.white),
                  ),
                  Text(
                    '${_time(_c.value.position)} / ${_time(_c.value.duration)}',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ]),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Status, file name and actions for the video on screen (GAL-9, GAL-10).
class _InfoPanel extends StatelessWidget {
  const _InfoPanel({
    required this.item,
    required this.busy,
    required this.onRetryUpload,
    required this.onRetryPhotos,
    required this.onRetryRender,
    required this.onDelete,
  });

  final VideoItem item;
  final bool busy;
  final VoidCallback onRetryUpload;
  final VoidCallback onRetryPhotos;
  final VoidCallback onRetryRender;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final local = item.recordedAt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    final inPhotos = item.savedToGallery || item.photosAssetId != null;
    final photos = inPhotos
        ? 'In Photos'
        : item.built
            ? 'Not in Photos'
            : 'Not built';
    final reason = item.uploadReason;
    final canRetryUpload = item.built && item.rendered &&
        const {
          UploadStatus.failed,
          UploadStatus.rejected,
          UploadStatus.notPaired,
          UploadStatus.waitingNetwork,
          UploadStatus.storageFull,
        }.contains(item.uploadStatus);
    final canRetryPhotos = item.built && item.rendered && !inPhotos;
    final canRetryRender = item.renderFailed && item.rawPath != null;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      color: panel,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Video #${item.number} · ${two(local.hour)}:${two(local.minute)}'
            '${formatLength(item.lengthSeconds).isEmpty ? '' : ' · ${formatLength(item.lengthSeconds)}'}',
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 4),
          Text(photos, style: const TextStyle(color: dim, fontSize: 13)),
          Text(
            'Upload: ${item.uploadStatus.label}${reason == null ? '' : ' – $reason'}',
            style: const TextStyle(color: dim, fontSize: 13),
          ),
          Text(item.fileName, style: const TextStyle(color: dim, fontSize: 12)),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 6, children: [
            if (canRetryUpload)
              OutlinedButton(onPressed: busy ? null : onRetryUpload, child: const Text('Retry upload')),
            if (canRetryPhotos)
              OutlinedButton(onPressed: busy ? null : onRetryPhotos, child: const Text('Retry Photos')),
            if (canRetryRender)
              OutlinedButton(onPressed: busy ? null : onRetryRender, child: const Text('Retry render')),
            OutlinedButton(
              onPressed: busy ? null : onDelete,
              style: OutlinedButton.styleFrom(foregroundColor: danger),
              child: const Text('Delete'),
            ),
          ]),
        ],
      ),
    );
  }
}
