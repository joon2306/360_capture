import 'package:booth_camera/models/active_event.dart';
import 'package:booth_camera/models/capture_settings.dart';
import 'package:booth_camera/models/gallery.dart';
import 'package:booth_camera/models/video_item.dart';
import 'package:flutter_test/flutter_test.dart';

VideoItem _item(
  String id, {
  String eventId = 'event-a',
  String eventName = 'Noel',
  DateTime? at,
  int number = 1,
  UploadStatus status = UploadStatus.queued,
  bool saved = true,
  String? finalPath = '/videos/x.mp4',
}) => VideoItem(
  mediaId: id,
  eventId: eventId,
  eventName: eventName,
  fileName: '$id.mp4',
  recordedAt: at ?? DateTime.utc(2026, 12, 3, 12),
  settings: CaptureSettings.templateDefaults(eventName: eventName),
  number: number,
  finalPath: finalPath,
  savedToGallery: saved,
  uploadStatus: status,
);

void main() {
  group('flash brightness (FL-4)', () {
    test('defaults to 100% and is stored in the settings JSON', () {
      final settings = CaptureSettings.templateDefaults(eventName: 'x');
      expect(settings.flashBrightness, 1.0);
      final restored = CaptureSettings.fromJson(
        settings.copyWith(flashBrightness: 0.4).toJson(),
      );
      expect(restored.flashBrightness, 0.4);
    });

    test('is kept between 10% and 100%', () {
      final settings = CaptureSettings.templateDefaults(eventName: 'x');
      expect(settings.copyWith(flashBrightness: 0.01).flashBrightness, 0.1);
      expect(settings.copyWith(flashBrightness: 3).flashBrightness, 1.0);
    });

    test('older settings without the field get the default', () {
      final json = CaptureSettings.templateDefaults(eventName: 'x').toJson()
        ..remove('flashBrightness');
      expect(CaptureSettings.fromJson(json).flashBrightness, 1.0);
    });

    test('reset to template default keeps the chosen brightness', () {
      final changed = CaptureSettings.templateDefaults(eventName: 'x')
          .copyWith(flashBrightness: 0.3);
      expect(changed.resetEffects().flashBrightness, 0.3);
    });
  });

  group('running event (NAV-7)', () {
    test('round-trips through JSON with its numbering', () {
      final event = ActiveEvent(
        id: 'e1',
        name: "Noel's 70th",
        startedAt: DateTime.utc(2026, 12, 24, 20),
        lastNumber: 12,
      );
      final restored = ActiveEvent.fromJson(event.toJson());
      expect(restored.id, 'e1');
      expect(restored.name, "Noel's 70th");
      expect(restored.startedAt, DateTime.utc(2026, 12, 24, 20));
      expect(restored.lastNumber, 12);
    });
  });

  group('video records', () {
    test('a record without an event id is grouped by its event name', () {
      final json = _item('old').toJson()..remove('eventId');
      expect(VideoItem.fromJson(json).eventId, 'Noel');
    });

    test('keeps the Photos identifier, thumbnail and length through JSON', () {
      final item = _item('a').copyWith(
        thumbPath: '/videos/a.thumb.jpg',
        lengthSeconds: 21.5,
        photosAssetId: 'ABC/L0/001',
      );
      final restored = VideoItem.fromJson(item.toJson());
      expect(restored.thumbPath, '/videos/a.thumb.jpg');
      expect(restored.lengthSeconds, 21.5);
      expect(restored.photosAssetId, 'ABC/L0/001');
      expect(restored.eventId, 'event-a');
    });

    test('copyWith keeps the event id', () {
      expect(_item('a').copyWith(attempts: 2).eventId, 'event-a');
    });
  });

  group('gallery (GAL-3 to GAL-5)', () {
    test('events are listed newest first with their counts', () {
      final items = [
        _item(
          'old',
          eventId: 'smith',
          eventName: 'Smith Wedding',
          at: DateTime.utc(2026, 6, 1),
        ),
        _item('a', at: DateTime.utc(2026, 12, 3, 9)),
        _item('b', at: DateTime.utc(2026, 12, 3, 10)),
      ];
      final events = eventSummaries(items);
      expect([for (final e in events) e.name], ['Noel', 'Smith Wedding']);
      expect(events.first.count, 2);
    });

    test('an event shows its videos newest first', () {
      final items = [
        _item('early', number: 1, at: DateTime.utc(2026, 12, 3, 9)),
        _item('late', number: 2, at: DateTime.utc(2026, 12, 3, 10)),
        _item('other', eventId: 'other', at: DateTime.utc(2026, 12, 3, 11)),
      ];
      expect(
        [for (final v in eventVideos(items, 'event-a')) v.mediaId],
        ['late', 'early'],
      );
    });

    test('the header counts uploads, waiting and failures', () {
      final items = [
        _item('1', status: UploadStatus.uploaded),
        _item('2', status: UploadStatus.waitingNetwork),
        _item('3', status: UploadStatus.rejected),
      ];
      expect(UploadSummary.of(items).text, 'Uploaded 1 · Waiting 1 · Failed 1');
    });

    test('uploaded takes stay built and counted after local cleanup', () {
      final local = _item(
        'take',
        status: UploadStatus.uploaded,
      ).copyWith(photosAssetId: 'ABC/L0/001');
      final cleaned = VideoItem.fromJson(
        local.copyWith(clearFinal: true).toJson(),
      );
      expect(cleaned.rendered, isFalse);
      expect(cleaned.built, isTrue);
      expect(markFor(cleaned), MarkKind.uploaded);
      expect(UploadSummary.of([cleaned]).uploaded, 1);
    });

    test('a failed render is excluded from the upload summary', () {
      final failed = _item(
        'failed',
        saved: false,
        finalPath: null,
      ).copyWith(renderFailed: true);
      expect(failed.built, isFalse);
      expect(markFor(failed), MarkKind.notFinished);
      expect(UploadSummary.of([failed]).waiting, 0);
    });

    test('marks follow the status rules (GAL-4)', () {
      expect(
        markFor(_item('a', status: UploadStatus.uploaded)),
        MarkKind.uploaded,
      );
      expect(
        markFor(_item('b', status: UploadStatus.uploading)),
        MarkKind.pending,
      );
      expect(
        markFor(_item('c', status: UploadStatus.storageFull)),
        MarkKind.waiting,
      );
      expect(
        markFor(_item('d', status: UploadStatus.notPaired)),
        MarkKind.failed,
      );
      expect(markFor(_item('e', saved: false)), MarkKind.notInPhotos);
    });

    test('length reads as the spec example: 21.5 s is 0:21', () {
      expect(formatLength(21.5), '0:21');
      expect(formatLength(null), '');
    });
  });
}
