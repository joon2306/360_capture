import 'dart:io';

import 'package:flutter/material.dart';

import '../models/video_item.dart';
import '../services/app_services.dart';
import '../services/video_pipeline.dart';
import '../ui/style.dart';
import '../ui/video_thumbnail.dart';

/// Event videos (spec 9.4, UP-8): every video made by the app, with its status.
class EventVideosScreen extends StatefulWidget {
  const EventVideosScreen({super.key});

  @override
  State<EventVideosScreen> createState() => _EventVideosScreenState();
}

class _EventVideosScreenState extends State<EventVideosScreen> {
  final _services = AppServices.instance;
  final _busy = <String>{};

  List<VideoItem> get _items {
    final list = [..._services.uploads.items]
      ..sort((a, b) => b.recordedAt.compareTo(a.recordedAt));
    return list;
  }

  Future<void> _retryRender(VideoItem item) async {
    setState(() => _busy.add(item.mediaId));
    try {
      var updated = await renderItem(
        item: item,
        store: _services.store,
        native: _services.native,
      );
      if (updated.rendered) {
        updated = await saveItemToGallery(item: updated, native: _services.native);
      }
      await _services.uploads.patch(
        item.mediaId,
        (current) => current.copyWith(
          finalPath: updated.finalPath,
          clearRaw: updated.savedToGallery,
          renderFailed: updated.renderFailed,
          savedToGallery: current.savedToGallery || updated.savedToGallery,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy.remove(item.mediaId));
    }
  }

  Future<void> _retryGallery(VideoItem item) async {
    setState(() => _busy.add(item.mediaId));
    try {
      final updated = await saveItemToGallery(item: item, native: _services.native);
      if (updated.savedToGallery) {
        await _services.uploads.patch(
          item.mediaId,
          (current) => current.copyWith(savedToGallery: true, clearRaw: true),
        );
      }
    } finally {
      if (mounted) setState(() => _busy.remove(item.mediaId));
    }
  }

  Future<void> _deleteRaw(VideoItem item) async {
    final raw = item.rawPath;
    if (raw != null) {
      try {
        await File(raw).delete();
      } on FileSystemException {
        // Already gone.
      }
    }
    await _services.uploads.remove(item.mediaId);
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      backgroundColor: paper,
      appBar: AppBar(
        title: const Text('Event videos'),
        backgroundColor: paper,
        surfaceTintColor: Colors.transparent,
      ),
      body: ListenableBuilder(
        listenable: _services.uploads,
        builder: (context, _) {
          final list = _items;
          if (items.isEmpty && list.isEmpty) {
            return const Center(
              child: Padding(
                padding: EdgeInsets.all(28),
                child: Text('No videos yet. Launch an event to make the first one.',
                    textAlign: TextAlign.center, style: TextStyle(color: muted)),
              ),
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            itemCount: list.length,
            itemBuilder: (context, i) => _VideoTile(
              item: list[i],
              busy: _busy.contains(list[i].mediaId),
              onRetryRender: () => _retryRender(list[i]),
              onRetryGallery: () => _retryGallery(list[i]),
              onRetryUpload: () => _services.uploads.retry(list[i].mediaId),
              onDelete: () => _deleteRaw(list[i]),
            ),
          );
        },
      ),
    );
  }
}

class _VideoTile extends StatelessWidget {
  const _VideoTile({
    required this.item,
    required this.busy,
    required this.onRetryRender,
    required this.onRetryGallery,
    required this.onRetryUpload,
    required this.onDelete,
  });

  final VideoItem item;
  final bool busy;
  final VoidCallback onRetryRender;
  final VoidCallback onRetryGallery;
  final VoidCallback onRetryUpload;
  final VoidCallback onDelete;

  String get _title {
    final local = item.recordedAt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Video #${item.number} · ${two(local.hour)}:${two(local.minute)}';
  }

  String get _status {
    if (item.renderFailed) return 'Could not be finished – raw clip kept';
    if (!item.rendered) return 'Processing';
    if (!item.savedToGallery) return 'Not saved to Photos yet';
    return item.uploadStatus.label;
  }

  bool get _canRetryUpload =>
      item.rendered &&
      (item.uploadStatus == UploadStatus.failed ||
          item.uploadStatus == UploadStatus.rejected ||
          item.uploadStatus == UploadStatus.notPaired ||
          item.uploadStatus == UploadStatus.waitingNetwork ||
          item.uploadStatus == UploadStatus.storageFull);

  @override
  Widget build(BuildContext context) {
    final path = item.finalPath;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE8EAE4)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 56,
          height: 100,
          decoration: BoxDecoration(color: ink, borderRadius: BorderRadius.circular(10)),
          clipBehavior: Clip.antiAlias,
          child: path != null ? VideoThumbnail(path: path) : const Icon(Icons.movie_outlined, color: Colors.white54),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_title, style: const TextStyle(color: ink, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(_status, style: const TextStyle(color: muted)),
              if (item.uploadReason != null && item.rendered)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(item.uploadReason!, style: const TextStyle(color: muted, fontSize: 12)),
                ),
              const SizedBox(height: 8),
              if (busy)
                const LinearProgressIndicator(color: ink)
              else
                Wrap(spacing: 8, runSpacing: 6, children: [
                  if (item.renderFailed) ...[
                    OutlinedButton(onPressed: onRetryRender, child: const Text('Retry')),
                    OutlinedButton(onPressed: onDelete, child: const Text('Delete')),
                  ],
                  if (item.rendered && !item.savedToGallery)
                    OutlinedButton(onPressed: onRetryGallery, child: const Text('Save to Photos')),
                  if (_canRetryUpload)
                    OutlinedButton(onPressed: onRetryUpload, child: const Text('Retry')),
                ]),
            ],
          ),
        ),
      ]),
    );
  }
}
