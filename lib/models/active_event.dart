/// The event that is running on this iPhone, saved so it survives a restart
/// and a visit to another screen (v2 NAV-2, NAV-7).
class ActiveEvent {
  const ActiveEvent({
    required this.id,
    required this.name,
    required this.startedAt,
    this.lastNumber = 0,
  });

  /// Random id, shared by every video of the event (`VideoItem.eventId`).
  final String id;

  /// Locked while the event runs, so one event never splits across two albums
  /// or server folders (NAV-5).
  final String name;

  /// When the event was launched, UTC.
  final DateTime startedAt;

  /// Highest video number handed out. Deleted takes are not reused (PV-6).
  final int lastNumber;

  ActiveEvent copyWith({int? lastNumber}) => ActiveEvent(
        id: id,
        name: name,
        startedAt: startedAt,
        lastNumber: lastNumber ?? this.lastNumber,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'startedAt': startedAt.toUtc().toIso8601String(),
        'lastNumber': lastNumber,
      };

  factory ActiveEvent.fromJson(Map<String, Object?> json) => ActiveEvent(
        id: json['id']! as String,
        name: json['name']! as String,
        startedAt: DateTime.parse(json['startedAt']! as String).toUtc(),
        lastNumber: (json['lastNumber'] as num?)?.toInt() ?? 0,
      );
}
