import 'video_item.dart';

/// One event on this iPhone, for the Event picker (GAL-5).
class EventSummary {
  const EventSummary({
    required this.id,
    required this.name,
    required this.newest,
    required this.count,
  });

  final String id;
  final String name;

  /// Recording time of the newest video, used to order the picker.
  final DateTime newest;
  final int count;
}

/// Events recorded on this iPhone, newest first (GAL-5).
List<EventSummary> eventSummaries(Iterable<VideoItem> items) {
  final byId = <String, List<VideoItem>>{};
  for (final item in items) {
    byId.putIfAbsent(item.eventId, () => []).add(item);
  }
  final summaries = [
    for (final entry in byId.entries)
      EventSummary(
        id: entry.key,
        name: entry.value.reduce((a, b) => a.recordedAt.isAfter(b.recordedAt) ? a : b).eventName,
        newest: entry.value.map((i) => i.recordedAt).reduce((a, b) => a.isAfter(b) ? a : b),
        count: entry.value.length,
      ),
  ];
  summaries.sort((a, b) => b.newest.compareTo(a.newest));
  return summaries;
}

/// The videos of one event, newest first (GAL-3).
List<VideoItem> eventVideos(Iterable<VideoItem> items, String eventId) {
  final list = [
    for (final item in items)
      if (item.eventId == eventId) item,
  ];
  list.sort((a, b) {
    final byTime = b.recordedAt.compareTo(a.recordedAt);
    return byTime != 0 ? byTime : b.number.compareTo(a.number);
  });
  return list;
}

/// Counts for the header, "Uploaded 12 · Waiting 1 · Failed 0" (GAL-5).
class UploadSummary {
  const UploadSummary({required this.uploaded, required this.waiting, required this.failed});

  final int uploaded;
  final int waiting;
  final int failed;

  factory UploadSummary.of(Iterable<VideoItem> items) {
    var uploaded = 0;
    var waiting = 0;
    var failed = 0;
    for (final item in items) {
      if (!item.built) continue;
      switch (item.uploadStatus) {
        case UploadStatus.uploaded:
          uploaded++;
        case UploadStatus.queued:
        case UploadStatus.uploading:
        case UploadStatus.waitingNetwork:
        case UploadStatus.storageFull:
          waiting++;
        case UploadStatus.failed:
        case UploadStatus.rejected:
        case UploadStatus.notPaired:
          failed++;
      }
    }
    return UploadSummary(uploaded: uploaded, waiting: waiting, failed: failed);
  }

  String get text => 'Uploaded $uploaded · Waiting $waiting · Failed $failed';
}

/// The small mark on a gallery thumbnail (GAL-4).
enum MarkKind { uploaded, pending, waiting, failed, notInPhotos, notFinished }

MarkKind markFor(VideoItem item) {
  if (!item.built) return MarkKind.notFinished;
  if (!item.savedToGallery && item.photosAssetId == null) {
    return MarkKind.notInPhotos;
  }
  return switch (item.uploadStatus) {
    UploadStatus.uploaded => MarkKind.uploaded,
    UploadStatus.queued || UploadStatus.uploading => MarkKind.pending,
    UploadStatus.waitingNetwork || UploadStatus.storageFull => MarkKind.waiting,
    UploadStatus.failed || UploadStatus.rejected || UploadStatus.notPaired => MarkKind.failed,
  };
}

/// "0:21" for 21.5 seconds. Whole seconds, rounded down, as in the spec.
String formatLength(double? seconds) {
  if (seconds == null) return '';
  final total = seconds.floor();
  return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
}
