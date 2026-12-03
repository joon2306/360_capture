import 'dart:convert';
import 'dart:io';

import 'package:booth_camera/models/capture_settings.dart';
import 'package:booth_camera/models/video_item.dart';
import 'package:booth_camera/services/fotoshare_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _address = 'http://192.168.1.20:8080';

VideoItem _item() => VideoItem(
  mediaId: 'media-1',
  eventName: "Noel's 70th",
  fileName: 'noels-70th_20261224_201533.mp4',
  recordedAt: DateTime.utc(2026, 12, 24, 20, 15, 33),
  settings: CaptureSettings.templateDefaults(eventName: "Noel's 70th"),
);

Pairing _pairing() =>
    const Pairing(address: _address, serverId: 'srv', deviceToken: 'token');

void main() {
  late File video;

  setUpAll(() async {
    final dir = await Directory.systemTemp.createTemp('booth-api-test-');
    addTearDown(() => dir.delete(recursive: true));
    video = File('${dir.path}/video.mp4')
      ..writeAsBytesSync(List<int>.generate(10 * 1024, (i) => i % 251));
  });

  group('pairing (CAP-25)', () {
    test(
      'stores the address, serverId and deviceToken from the reply',
      () async {
        final api = FotoshareApi(
          MockClient((request) async {
            expect(request.url.path, '/api/pair');
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['pairingToken'], 'qr-token');
            expect(body['deviceName'], 'Booth Camera iPhone');
            return http.Response(
              jsonEncode({'serverId': 'srv', 'deviceToken': 'device-token'}),
              201,
            );
          }),
        );
        final pairing = await api.pair(
          qr: {
            'address': _address,
            'pairingToken': 'qr-token',
            'serverId': 'srv',
          },
          deviceName: 'Booth Camera iPhone',
        );
        expect(pairing.address, _address);
        expect(pairing.serverId, 'srv');
        expect(pairing.deviceToken, 'device-token');
      },
    );

    test('refuses a reply whose serverId does not match the QR code', () async {
      final api = FotoshareApi(
        MockClient(
          (_) async => http.Response(
            jsonEncode({'serverId': 'other', 'deviceToken': 't'}),
            201,
          ),
        ),
      );
      expect(
        () => api.pair(
          qr: {'address': _address, 'pairingToken': 'x', 'serverId': 'srv'},
          deviceName: 'Booth',
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('health (CAP-26)', () {
    test('reads version and free space', () async {
      final api = FotoshareApi(
        MockClient((request) async {
          expect(request.url.path, '/api/health');
          return http.Response(
            jsonEncode({
              'version': '0.4.0',
              'freeBytes': 1000,
              'albumWritable': true,
            }),
            200,
          );
        }),
      );
      final health = await api.health(_address);
      expect(health.version, '0.4.0');
      expect(health.freeBytes, 1000);
      expect(health.albumWritable, isTrue);
    });
  });

  group('upload (UP-1 to UP-5, 9.4)', () {
    test('a clean upload starts, sends chunks and completes', () async {
      final calls = <String>[];
      final api = FotoshareApi(
        MockClient((request) async {
          calls.add('${request.method} ${request.url.path}');
          expect(request.headers['Authorization'], 'Bearer token');
          if (request.url.path == '/api/uploads' && request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['mediaId'], 'media-1');
            expect(body['eventName'], "Noel's 70th");
            expect(body['size'], 10 * 1024);
            expect(body['recordedAt'], '2026-12-24T20:15:33.000Z');
            return http.Response(
              jsonEncode({'uploadId': 'u1', 'receivedBytes': 0}),
              201,
            );
          }
          if (request.url.path == '/api/uploads/u1/chunks') {
            expect(request.headers['Upload-Offset'], '0');
            return http.Response('', 204, headers: {'Upload-Offset': '10240'});
          }
          if (request.url.path == '/api/uploads/u1/complete') {
            return http.Response('{}', 201);
          }
          return http.Response('unexpected', 500);
        }),
      );
      await api.upload(pairing: _pairing(), item: _item(), file: video);
      expect(calls, [
        'POST /api/uploads',
        'PUT /api/uploads/u1/chunks',
        'POST /api/uploads/u1/complete',
      ]);
    });

    test('an already uploaded video is not sent again', () async {
      final api = FotoshareApi(
        MockClient(
          (request) async => http.Response(
            jsonEncode({'alreadyUploaded': true, 'uploadId': 'u1'}),
            200,
          ),
        ),
      );
      await api.upload(pairing: _pairing(), item: _item(), file: video);
    });

    test(
      'storage full (507) is transient and keeps the video queued',
      () async {
        final api = FotoshareApi(
          MockClient((_) async => http.Response('{}', 507)),
        );
        await expectLater(
          api.upload(pairing: _pairing(), item: _item(), file: video),
          throwsA(
            isA<UploadProblem>()
                .having((p) => p.status, 'status', UploadStatus.storageFull)
                .having((p) => p.transient, 'transient', isTrue),
          ),
        );
      },
    );

    test('unsupported media (415) is rejected and not retried', () async {
      final api = FotoshareApi(
        MockClient(
          (_) async => http.Response(jsonEncode({'error': 'unreadable'}), 415),
        ),
      );
      await expectLater(
        api.upload(pairing: _pairing(), item: _item(), file: video),
        throwsA(
          isA<UploadProblem>()
              .having((p) => p.status, 'status', UploadStatus.rejected)
              .having((p) => p.transient, 'transient', isFalse),
        ),
      );
    });

    test('unauthorised (401) marks the video not paired', () async {
      final api = FotoshareApi(
        MockClient((_) async => http.Response('{}', 401)),
      );
      await expectLater(
        api.upload(pairing: _pairing(), item: _item(), file: video),
        throwsA(
          isA<UploadProblem>().having(
            (p) => p.status,
            'status',
            UploadStatus.notPaired,
          ),
        ),
      );
    });

    test(
      'a checksum mismatch (422) restarts the upload from the beginning',
      () async {
        var completes = 0;
        var starts = 0;
        final api = FotoshareApi(
          MockClient((request) async {
            if (request.url.path == '/api/uploads') {
              starts++;
              return http.Response(jsonEncode({'uploadId': 'u$starts'}), 201);
            }
            if (request.url.path.endsWith('/chunks')) {
              return http.Response('', 204);
            }
            if (request.url.path.endsWith('/complete')) {
              completes++;
              return http.Response('{}', completes == 1 ? 422 : 201);
            }
            return http.Response('unexpected', 500);
          }),
        );
        await api.upload(pairing: _pairing(), item: _item(), file: video);
        expect(starts, 2);
        expect(completes, 2);
      },
    );

    test('repeated checksum mismatches fall back to queue backoff', () async {
      var starts = 0;
      final api = FotoshareApi(
        MockClient((request) async {
          if (request.url.path == '/api/uploads') {
            starts++;
            return http.Response('{"uploadId":"upload"}', 201);
          }
          if (request.url.path.endsWith('/chunks')) {
            return http.Response('', 204);
          }
          return http.Response('', 422);
        }),
      );

      await expectLater(
        api.upload(pairing: _pairing(), item: _item(), file: video),
        throwsA(
          isA<UploadProblem>()
              .having(
                (problem) => problem.status,
                'status',
                UploadStatus.queued,
              )
              .having((problem) => problem.transient, 'transient', isTrue),
        ),
      );
      expect(starts, 3);
    });

    test('a retry resumes from the byte count the server reports', () async {
      final offsets = <String>[];
      final api = FotoshareApi(
        MockClient((request) async {
          if (request.url.path == '/api/uploads') {
            // The server already has the first 4 KB of a previous attempt.
            return http.Response(
              jsonEncode({'uploadId': 'u1', 'receivedBytes': 4096}),
              200,
            );
          }
          if (request.url.path.endsWith('/chunks')) {
            offsets.add(request.headers['Upload-Offset']!);
            return http.Response('', 204);
          }
          return http.Response('{}', 201);
        }),
      );
      await api.upload(pairing: _pairing(), item: _item(), file: video);
      expect(offsets, ['4096']);
    });
  });

  test('retry delays follow the Saver: 5 s, doubling, capped at 5 minutes', () {
    expect(uploadRetryDelay(0), const Duration(seconds: 5));
    expect(uploadRetryDelay(1), const Duration(seconds: 10));
    expect(uploadRetryDelay(2), const Duration(seconds: 20));
    expect(uploadRetryDelay(6), const Duration(seconds: 300));
    expect(uploadRetryDelay(50), const Duration(seconds: 300));
  });
}
