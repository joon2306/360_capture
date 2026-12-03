import 'dart:io';

import 'package:path/path.dart' as p;

import '../models/render_plan.dart';
import '../models/video_item.dart';
import 'app_store.dart';
import 'booth_native.dart';

/// Turns a raw clip into the final video (spec section 8). Returns the item
/// with [VideoItem.finalPath] set, or with [VideoItem.renderFailed] set when
/// the render did not finish. The raw clip is kept in that case (OUT-4).
Future<VideoItem> renderItem({
  required VideoItem item,
  required AppStore store,
  required BoothNative native,
}) async {
  final raw = item.rawPath;
  if (raw == null) return item.copyWith(renderFailed: true);
  try {
    await store.ensureDirs();
    final plan = buildRenderPlan(item.settings);
    final settings = item.settings;
    final outputPath = p.join(store.videosDir.path, '${item.mediaId}.mp4');
    final rendered = await native.render(
      clipPath: raw,
      outputPath: outputPath,
      plan: plan,
      overlayPath: settings.overlayPath,
      music: settings.musicPath == null
          ? null
          : MusicMix(
              path: settings.musicPath!,
              startSeconds: settings.musicStartSeconds,
              durationSeconds: plan.seconds,
              volume: settings.musicVolume,
              fadeOut: settings.musicFadeOut,
            ),
    );
    return item.copyWith(finalPath: rendered, renderFailed: false);
  } on Object {
    return item.copyWith(renderFailed: true);
  }
}

/// Saves the final video to the event's Photos album (OUT-1 to OUT-3). When
/// the save works, the raw clip is deleted (OUT-4). Returns the item with
/// [VideoItem.savedToGallery] set to the result.
Future<VideoItem> saveItemToGallery({
  required VideoItem item,
  required BoothNative native,
}) async {
  final path = item.finalPath;
  if (path == null) return item;
  var saved = false;
  try {
    saved = await native.saveToPhotos(
      path: path,
      album: item.eventName,
      recordedAt: item.recordedAt,
    );
  } on Object {
    saved = false;
  }
  if (!saved) return item.copyWith(savedToGallery: false);
  final raw = item.rawPath;
  if (raw != null) {
    try {
      await File(raw).delete();
    } on FileSystemException {
      // Already gone.
    }
  }
  return item.copyWith(savedToGallery: true, clearRaw: true);
}
