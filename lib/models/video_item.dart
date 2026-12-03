import 'capture_settings.dart';

/// Where a video is in the upload to Fotoshare (spec 9.4, UP-8).
enum UploadStatus {
  queued('Queued'),
  uploading('Uploading'),
  uploaded('Uploaded'),
  waitingNetwork('Waiting for network'),
  storageFull('Server storage full'),
  rejected('Rejected by server'),
  notPaired('Not paired'),
  failed('Failed');

  const UploadStatus(this.label);
  final String label;

  /// Statuses the upload engine still has to deliver.
  bool get pending =>
      this == queued ||
      this == uploading ||
      this == waitingNetwork ||
      this == storageFull;

  static UploadStatus fromName(String? name) => UploadStatus.values.firstWhere(
        (s) => s.name == name,
        orElse: () => UploadStatus.queued,
      );
}

/// One recording of the event, from the spin to the server (spec 7 to 9).
class VideoItem {
  VideoItem({
    required this.mediaId,
    required this.eventName,
    required this.fileName,
    required this.recordedAt,
    required this.settings,
    String? eventId,
    this.number = 0,
    this.rawPath,
    this.finalPath,
    this.thumbPath,
    this.lengthSeconds,
    this.renderFailed = false,
    this.savedToGallery = false,
    this.photosAssetId,
    this.uploadStatus = UploadStatus.queued,
    this.uploadReason,
    this.attempts = 0,
  }) : eventId = eventId ?? eventName;

  /// UUID, the idempotency key on the server (UP-1).
  final String mediaId;

  /// The event this video belongs to (the ActiveEvent id). Older records
  /// without one are grouped by event name.
  final String eventId;
  final String eventName;

  /// `<event-slug>_<yyyyMMdd_HHmmss>.mp4` (OUT-2).
  final String fileName;

  /// When the recording started, UTC (OUT-3, UP-2).
  final DateTime recordedAt;

  /// Settings used for this recording. Kept so a failed render can be retried
  /// with the same effects.
  final CaptureSettings settings;

  /// Number within the event, shown as "Video #N".
  final int number;

  /// The raw clip, kept until the final video is saved (OUT-4).
  final String? rawPath;

  /// The rendered video in app storage. Removed after both the Photos save
  /// and the upload have succeeded (OUT-4); the viewer then plays from Photos.
  final String? finalPath;

  /// A JPEG of the first frame. Kept after [finalPath] is removed, so the
  /// gallery never needs Photos to draw a thumbnail (v2 section 7).
  final String? thumbPath;

  /// Length of the final video in seconds, for the gallery grid ("0:21").
  final double? lengthSeconds;

  final bool renderFailed;
  final bool savedToGallery;

  /// The Photos local identifier, set when the video is saved to Photos. It is
  /// how the viewer finds the video after the app's copy is gone (GAL-11).
  final String? photosAssetId;
  final UploadStatus uploadStatus;
  final String? uploadReason;
  final int attempts;

  /// Whether the queue still has a local render to upload or save.
  bool get rendered => finalPath != null;

  /// Whether the render succeeded, including after local copy cleanup.
  bool get built =>
      !renderFailed && (rendered || savedToGallery || photosAssetId != null);

  /// The app's own copy can go once both the gallery save and the upload
  /// have succeeded (OUT-4, 9.1).
  bool get canDeleteLocalCopy =>
      savedToGallery && uploadStatus == UploadStatus.uploaded;

  VideoItem copyWith({
    String? rawPath,
    bool clearRaw = false,
    String? finalPath,
    bool clearFinal = false,
    String? thumbPath,
    double? lengthSeconds,
    bool? renderFailed,
    bool? savedToGallery,
    String? photosAssetId,
    UploadStatus? uploadStatus,
    String? uploadReason,
    bool clearReason = false,
    int? attempts,
  }) =>
      VideoItem(
        mediaId: mediaId,
        eventId: eventId,
        eventName: eventName,
        fileName: fileName,
        recordedAt: recordedAt,
        settings: settings,
        number: number,
        rawPath: clearRaw ? null : (rawPath ?? this.rawPath),
        finalPath: clearFinal ? null : (finalPath ?? this.finalPath),
        thumbPath: thumbPath ?? this.thumbPath,
        lengthSeconds: lengthSeconds ?? this.lengthSeconds,
        renderFailed: renderFailed ?? this.renderFailed,
        savedToGallery: savedToGallery ?? this.savedToGallery,
        photosAssetId: photosAssetId ?? this.photosAssetId,
        uploadStatus: uploadStatus ?? this.uploadStatus,
        uploadReason: clearReason ? null : (uploadReason ?? this.uploadReason),
        attempts: attempts ?? this.attempts,
      );

  Map<String, Object?> toJson() => {
        'mediaId': mediaId,
        'eventId': eventId,
        'eventName': eventName,
        'fileName': fileName,
        'recordedAt': recordedAt.toUtc().toIso8601String(),
        'settings': settings.toJson(),
        'number': number,
        'rawPath': rawPath,
        'finalPath': finalPath,
        'thumbPath': thumbPath,
        'lengthSeconds': lengthSeconds,
        'renderFailed': renderFailed,
        'savedToGallery': savedToGallery,
        'photosAssetId': photosAssetId,
        'uploadStatus': uploadStatus.name,
        'uploadReason': uploadReason,
        'attempts': attempts,
      };

  factory VideoItem.fromJson(Map<String, Object?> json) => VideoItem(
        mediaId: json['mediaId']! as String,
        eventId: json['eventId'] as String?,
        eventName: json['eventName']! as String,
        fileName: json['fileName']! as String,
        recordedAt: DateTime.parse(json['recordedAt']! as String).toUtc(),
        settings: CaptureSettings.fromJson(
          (json['settings']! as Map).cast<String, Object?>(),
        ),
        number: (json['number'] as num?)?.toInt() ?? 0,
        rawPath: json['rawPath'] as String?,
        finalPath: json['finalPath'] as String?,
        thumbPath: json['thumbPath'] as String?,
        lengthSeconds: (json['lengthSeconds'] as num?)?.toDouble(),
        renderFailed: (json['renderFailed'] as bool?) ?? false,
        savedToGallery: (json['savedToGallery'] as bool?) ?? false,
        photosAssetId: json['photosAssetId'] as String?,
        uploadStatus: UploadStatus.fromName(json['uploadStatus'] as String?),
        uploadReason: json['uploadReason'] as String?,
        attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      );
}

/// "Noel's 70th" becomes "noels-70th" (OUT-2).
String slugify(String name) {
  final slug = name
      .toLowerCase()
      .replaceAll(RegExp(r"[^a-z0-9]+"), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return slug.isEmpty ? 'event' : slug;
}

/// `noels-70th_20261224_201533.mp4` for a recording started at [recordedAt]
/// (UTC or local, formatted in the same clock it is given).
String videoFileName(String eventName, DateTime recordedAt) {
  String two(int v) => v.toString().padLeft(2, '0');
  final d = recordedAt;
  final stamp = '${d.year}${two(d.month)}${two(d.day)}_'
      '${two(d.hour)}${two(d.minute)}${two(d.second)}';
  return '${slugify(eventName)}_$stamp.mp4';
}
