/// Event setup from the Capture settings screen (spec section 5).
///
/// Everything here is plain data plus the length arithmetic. The frame
/// mapping that turns these settings into video frames lives in
/// render_plan.dart.
library;

/// Speeds the operator can pick, as multiples of real time (v3 STAB-4).
const List<double> speedChoices = [0.5, 1.0, 1.5, 2.0, 3.0, 4.0];

const int minSegments = 1;
const int maxSegments = 6;
const double minSegmentSeconds = 0.5;
const double maxSegmentSeconds = 10.0;
const int maxEventNameLength = 100;

const double defaultMotionThreshold = 0.6;
const double minMotionThreshold = 0.2;
const double maxMotionThreshold = 2.0;
const double defaultMotionConfirmSeconds = 0.5;

/// Flash brightness, 10–100% (FL-4). The lowest setting still gives the done
/// blinks.
const double minFlashBrightness = 0.1;
const double defaultFlashBrightness = 1.0;
const double minMotionConfirmSeconds = 0.1;
const double maxMotionConfirmSeconds = 1.0;

/// Human label for a speed, for example "Slow-mo 0.5×" or "Rapid 2×".
String speedLabel(double speed) {
  final n = formatMultiple(speed);
  if (speed < 1) return 'Slow-mo $n×';
  if (speed == 1) return 'Normal 1×';
  return 'Rapid $n×';
}

/// "2" for 2.0 and "1.5" for 1.5.
String formatMultiple(double value) {
  if (value == value.roundToDouble()) return value.toInt().toString();
  return value.toString();
}

/// One stretch of the recording (spec 5.3).
class Segment {
  const Segment({
    required this.seconds,
    required this.speed,
    required this.rewindSpeed,
  });

  /// Real-time length of the part of the recording this segment covers.
  final double seconds;

  /// Speed of the forward pass.
  final double speed;

  /// Speed of the rewind pass. Only used when [CaptureSettings.reverse] is on.
  final double rewindSpeed;

  /// Length of this segment in the forward pass of the final video.
  double get forwardSeconds => seconds / speed;

  /// Length of this segment in the rewind pass of the final video.
  double get rewindSeconds => seconds / rewindSpeed;

  Segment copyWith({double? seconds, double? speed, double? rewindSpeed}) =>
      Segment(
        seconds: seconds ?? this.seconds,
        speed: speed ?? this.speed,
        rewindSpeed: rewindSpeed ?? this.rewindSpeed,
      );

  Map<String, Object?> toJson() => {
        'seconds': seconds,
        'speed': speed,
        'rewindSpeed': rewindSpeed,
      };

  factory Segment.fromJson(Map<String, Object?> json) => Segment(
        seconds: (json['seconds'] as num).toDouble(),
        speed: (json['speed'] as num).toDouble(),
        rewindSpeed: (json['rewindSpeed'] as num).toDouble(),
      );
}

/// Everything the operator sets up for an event, except camera framing.
class CaptureSettings {
  const CaptureSettings({
    required this.eventName,
    required this.segments,
    required this.reverse,
    this.overlayPath,
    this.overlayName,
    this.musicPath,
    this.musicName,
    this.musicStartSeconds = 0,
    this.musicVolume = 0.75,
    this.musicFadeOut = true,
    this.motionThreshold = defaultMotionThreshold,
    this.motionConfirmSeconds = defaultMotionConfirmSeconds,
    this.flashBrightness = defaultFlashBrightness,
  });

  /// The template defaults from spec section 6.
  factory CaptureSettings.templateDefaults({String eventName = ''}) =>
      CaptureSettings(
        eventName: eventName,
        segments: const [
          Segment(seconds: 3.0, speed: 1.0, rewindSpeed: 0.5),
          Segment(seconds: 2.0, speed: 0.5, rewindSpeed: 2.0),
          Segment(seconds: 3.5, speed: 2.0, rewindSpeed: 2.0),
        ],
        reverse: true,
      );

  /// Trimmed, 1–100 characters (CAP-1).
  final String eventName;
  final List<Segment> segments;

  /// Whether the final video plays the recording backwards after the
  /// forward pass (CAP-10).
  final bool reverse;

  /// Absolute path of the overlay copy in app storage, and the name the
  /// operator picked (CAP-15).
  final String? overlayPath;
  final String? overlayName;

  final String? musicPath;
  final String? musicName;

  /// Where the soundtrack starts in the song, in seconds (CAP-19).
  final double musicStartSeconds;

  /// 0–1 (CAP-20).
  final double musicVolume;

  /// Fade the last second of the music (CAP-21).
  final bool musicFadeOut;

  /// Rotation rate in rad/s that counts as a spin (LE-5).
  final double motionThreshold;

  /// How long the rotation must stay above the threshold (LE-5).
  final double motionConfirmSeconds;

  /// Torch brightness while recording, 0.1–1.0 (FL-4).
  final double flashBrightness;

  /// Total real-time length of the recording (CAP-4).
  double get recordingSeconds =>
      segments.fold(0.0, (sum, s) => sum + s.seconds);

  /// Length of the final video, in seconds (CAP-8).
  double get finalSeconds {
    final forward = segments.fold(0.0, (sum, s) => sum + s.forwardSeconds);
    if (!reverse) return forward;
    return forward + segments.fold(0.0, (sum, s) => sum + s.rewindSeconds);
  }

  /// Lowest speed used anywhere in the video, which sets the capture frame
  /// rate (CAP-9). Rewind speeds count only when reverse is on.
  double get slowestSpeed {
    var slowest = double.infinity;
    for (final s in segments) {
      if (s.speed < slowest) slowest = s.speed;
      if (reverse && s.rewindSpeed < slowest) slowest = s.rewindSpeed;
    }
    return slowest;
  }

  /// Problems that stop the event from launching, empty when valid.
  List<String> get problems {
    final issues = <String>[];
    final name = eventName.trim();
    if (name.isEmpty || name.length > maxEventNameLength) {
      issues.add('Event name must be 1–$maxEventNameLength characters');
    }
    if (segments.length < minSegments || segments.length > maxSegments) {
      issues.add('Use 1–$maxSegments segments');
    }
    for (final s in segments) {
      if (s.seconds < minSegmentSeconds || s.seconds > maxSegmentSeconds) {
        issues.add('Segment lengths must be between 0.5 and 10 seconds');
        break;
      }
    }
    return issues;
  }

  bool get isValid => problems.isEmpty;

  /// Whether Save can be pressed while [typedName] is in the event name field.
  /// The draft's own name is only updated on Save, so check the typed one.
  bool canSaveWithName(String typedName) =>
      copyWith(eventName: typedName.trim()).isValid;

  CaptureSettings copyWith({
    String? eventName,
    List<Segment>? segments,
    bool? reverse,
    String? overlayPath,
    String? overlayName,
    bool clearOverlay = false,
    String? musicPath,
    String? musicName,
    bool clearMusic = false,
    double? musicStartSeconds,
    double? musicVolume,
    bool? musicFadeOut,
    double? motionThreshold,
    double? motionConfirmSeconds,
    double? flashBrightness,
  }) =>
      CaptureSettings(
        eventName: eventName ?? this.eventName,
        segments: segments ?? this.segments,
        reverse: reverse ?? this.reverse,
        overlayPath: clearOverlay ? null : (overlayPath ?? this.overlayPath),
        overlayName: clearOverlay ? null : (overlayName ?? this.overlayName),
        musicPath: clearMusic ? null : (musicPath ?? this.musicPath),
        musicName: clearMusic ? null : (musicName ?? this.musicName),
        musicStartSeconds: musicStartSeconds ?? this.musicStartSeconds,
        musicVolume: musicVolume ?? this.musicVolume,
        musicFadeOut: musicFadeOut ?? this.musicFadeOut,
        motionThreshold: motionThreshold ?? this.motionThreshold,
        motionConfirmSeconds:
            motionConfirmSeconds ?? this.motionConfirmSeconds,
        flashBrightness: (flashBrightness ?? this.flashBrightness)
            .clamp(minFlashBrightness, 1.0)
            .toDouble(),
      );

  /// Keeps the speed settings, the event name and the attachments, and only
  /// restores the effect values (spec section 5, "Reset to template default").
  CaptureSettings resetEffects() => CaptureSettings(
        eventName: eventName,
        segments: CaptureSettings.templateDefaults().segments,
        reverse: true,
        overlayPath: overlayPath,
        overlayName: overlayName,
        musicPath: musicPath,
        musicName: musicName,
        musicStartSeconds: musicStartSeconds,
        musicVolume: musicVolume,
        musicFadeOut: musicFadeOut,
        motionThreshold: motionThreshold,
        motionConfirmSeconds: motionConfirmSeconds,
        flashBrightness: flashBrightness,
      );

  Map<String, Object?> toJson() => {
        'eventName': eventName,
        'segments': [for (final s in segments) s.toJson()],
        'reverse': reverse,
        'overlayPath': overlayPath,
        'overlayName': overlayName,
        'musicPath': musicPath,
        'musicName': musicName,
        'musicStartSeconds': musicStartSeconds,
        'musicVolume': musicVolume,
        'musicFadeOut': musicFadeOut,
        'motionThreshold': motionThreshold,
        'motionConfirmSeconds': motionConfirmSeconds,
        'flashBrightness': flashBrightness,
      };

  factory CaptureSettings.fromJson(Map<String, Object?> json) {
    final defaults = CaptureSettings.templateDefaults();
    final rawSegments = json['segments'] as List<Object?>?;
    return CaptureSettings(
      eventName: (json['eventName'] as String?) ?? '',
      segments: rawSegments == null
          ? defaults.segments
          : [
              for (final s in rawSegments)
                _migrateSegment(
                  Segment.fromJson((s as Map).cast<String, Object?>()),
                ),
            ],
      reverse: (json['reverse'] as bool?) ?? true,
      overlayPath: json['overlayPath'] as String?,
      overlayName: json['overlayName'] as String?,
      musicPath: json['musicPath'] as String?,
      musicName: json['musicName'] as String?,
      musicStartSeconds: (json['musicStartSeconds'] as num?)?.toDouble() ?? 0,
      musicVolume: (json['musicVolume'] as num?)?.toDouble() ?? 0.75,
      musicFadeOut: (json['musicFadeOut'] as bool?) ?? true,
      motionThreshold: (json['motionThreshold'] as num?)?.toDouble() ??
          defaultMotionThreshold,
      motionConfirmSeconds:
          (json['motionConfirmSeconds'] as num?)?.toDouble() ??
              defaultMotionConfirmSeconds,
      flashBrightness: ((json['flashBrightness'] as num?)?.toDouble() ??
              defaultFlashBrightness)
          .clamp(minFlashBrightness, 1.0)
          .toDouble(),
    );
  }
}

/// Which lens the back camera uses (spec 4, CS-2).
enum CameraLens { wide, standard }

/// Lens and zoom saved in Camera settings (CS-5).
class CameraSettings {
  const CameraSettings({this.lens = CameraLens.wide, this.zoom = 1.0});

  final CameraLens lens;
  final double zoom;

  CameraSettings copyWith({CameraLens? lens, double? zoom}) => CameraSettings(
        lens: lens ?? this.lens,
        zoom: zoom ?? this.zoom,
      );

  Map<String, Object?> toJson() => {'lens': lens.name, 'zoom': zoom};

  factory CameraSettings.fromJson(Map<String, Object?> json) {
    final storedLens = json['lens'];
    final migratedFromStandard = storedLens == CameraLens.standard.name;
    return CameraSettings(
      lens: CameraLens.wide,
      zoom: migratedFromStandard
          ? 1.0
          : ((json['zoom'] as num?)?.toDouble() ?? 1.0),
    );
  }

  String get lensLabel => 'Ultra Wide';
}

Segment _migrateSegment(Segment s) => Segment(
      seconds: s.seconds,
      speed: s.speed < 0.5 ? 0.5 : s.speed,
      rewindSpeed: s.rewindSpeed < 0.5 ? 0.5 : s.rewindSpeed,
    );
