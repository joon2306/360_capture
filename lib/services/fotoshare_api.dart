import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../models/video_item.dart';

/// Pairing kept in secure storage (CAP-25).
class Pairing {
  const Pairing({
    required this.address,
    required this.serverId,
    required this.deviceToken,
  });

  /// Base address such as `http://192.168.1.20:8080`, no trailing slash.
  final String address;
  final String serverId;
  final String deviceToken;

  Pairing withAddress(String newAddress) => Pairing(
    address: newAddress,
    serverId: serverId,
    deviceToken: deviceToken,
  );
}

/// What `GET /api/health` reports (CAP-26).
class ServerHealth {
  const ServerHealth({
    required this.version,
    required this.freeBytes,
    required this.albumWritable,
  });

  final String version;
  final int freeBytes;
  final bool albumWritable;
}

/// A problem with one upload. [transient] problems are retried later with
/// backoff; the rest end with [status] (UP-5).
class UploadProblem implements Exception {
  const UploadProblem(this.status, this.message, {this.transient = false});

  final UploadStatus status;
  final String message;
  final bool transient;

  @override
  String toString() => message;
}

/// The server discarded the session after a checksum mismatch (422). The
/// upload starts again from the beginning (UP-5).
class _RestartUpload implements Exception {
  const _RestartUpload();
}

/// Backoff after the n-th transient failure, up to five minutes (UP-5).
Duration uploadRetryDelay(int attempt) {
  final exponent = min(max(attempt, 0), 6);
  return Duration(seconds: min(300, 5 * (1 << exponent)));
}

/// Talks to the Fotoshare server with the same calls as the Saver (spec 9.4).
class FotoshareApi {
  FotoshareApi(this._client, {String version = 'unknown'})
    : _appHeaders = {'X-Fotoshare-App': '$_appId/$version'};

  static const _appId = '360boothapp';
  final http.Client _client;
  final Map<String, String> _appHeaders;

  static const _chunkSize = 4 * 1024 * 1024;

  /// Pairs with the server using the QR payload, as the Saver does (CAP-25).
  Future<Pairing> pair({
    required Map<String, dynamic> qr,
    required String deviceName,
  }) async {
    final address = (qr['address'] as String).replaceAll(RegExp(r'/$'), '');
    final uri = Uri.parse(address).resolve('/api/pair');
    final response = await _client
        .post(
          uri,
          headers: {..._appHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'app': _appId,
            'deviceName': deviceName,
            'pairingToken': qr['pairingToken'],
          }),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 201) {
      throw StateError('Pairing failed: HTTP ${response.statusCode}');
    }
    final body = _decode(response.body);
    final serverId = body['serverId'] as String?;
    if (qr['serverId'] != null && qr['serverId'] != serverId) {
      throw StateError('The server did not match its pairing code');
    }
    final token = body['deviceToken'] as String?;
    if (serverId == null || token == null) {
      throw StateError('The server returned an incomplete pairing reply');
    }
    return Pairing(address: address, serverId: serverId, deviceToken: token);
  }

  Future<ServerHealth> health(String address) async {
    final response = await _client
        .get(Uri.parse(address).resolve('/api/health'), headers: _appHeaders)
        .timeout(const Duration(seconds: 5));
    if (response.statusCode != 200) {
      throw StateError('Health check failed: HTTP ${response.statusCode}');
    }
    final body = _decode(response.body);
    return ServerHealth(
      version: (body['version'] ?? 'unknown').toString(),
      freeBytes: (body['freeBytes'] as num?)?.toInt() ?? 0,
      albumWritable: (body['albumWritable'] as bool?) ?? false,
    );
  }

  /// Sends the device heartbeat (UP-9). Returns the HTTP status code.
  Future<int> heartbeat(Pairing pairing, Map<String, Object?> body) async {
    final response = await _client
        .post(
          Uri.parse(pairing.address).resolve('/api/devices/heartbeat'),
          headers: {
            ..._appHeaders,
            'Authorization': 'Bearer ${pairing.deviceToken}',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 5));
    return response.statusCode;
  }

  /// Uploads one finished video. Resumes from the server's byte count after
  /// transient failures and restarts when the server asks (UP-4, UP-5).
  Future<void> upload({
    required Pairing pairing,
    required VideoItem item,
    required File file,
  }) async {
    for (var restarts = 0; ; restarts++) {
      try {
        await _uploadOnce(pairing: pairing, item: item, file: file);
        return;
      } on _RestartUpload {
        if (restarts >= 2) {
          throw const UploadProblem(
            UploadStatus.queued,
            'Upload kept failing verification',
            transient: true,
          );
        }
      }
    }
  }

  Future<void> _uploadOnce({
    required Pairing pairing,
    required VideoItem item,
    required File file,
  }) async {
    final base = Uri.parse(pairing.address);
    final bytes = await file.length();
    final digest = await sha256.bind(file.openRead()).first;
    final headers = {
      ..._appHeaders,
      'Authorization': 'Bearer ${pairing.deviceToken}',
      'Content-Type': 'application/json',
    };

    // The mediaId is the idempotency key, so a retry never duplicates a video.
    final init = await _client
        .post(
          base.resolve('/api/uploads'),
          headers: headers,
          body: jsonEncode({
            'eventName': item.eventName,
            'fileName': item.fileName,
            'size': bytes,
            'sha256': digest.toString(),
            'recordedAt': item.recordedAt.toUtc().toIso8601String(),
            'mediaId': item.mediaId,
          }),
        )
        .timeout(const Duration(seconds: 30));
    final start = _decode(init.body);
    switch (init.statusCode) {
      case 200:
        // 200 with alreadyUploaded: the server has the video already.
        if (start['alreadyUploaded'] == true) return;
        break;
      case 201:
        break;
      case 507:
        throw const UploadProblem(
          UploadStatus.storageFull,
          'Server storage is full',
          transient: true,
        );
      case 415:
        throw _rejected(start);
      case 401:
        throw _notPaired();
      case 404 || 413:
        throw UploadProblem(
          UploadStatus.failed,
          'Upload start rejected (${init.statusCode})',
        );
      default:
        throw UploadProblem(
          UploadStatus.waitingNetwork,
          'Upload start failed (${init.statusCode})',
          transient: true,
        );
    }
    final id = start['uploadId'];
    if (id == null) {
      throw const UploadProblem(
        UploadStatus.waitingNetwork,
        'Upload start returned no uploadId',
        transient: true,
      );
    }
    var offset = (start['receivedBytes'] as num?)?.toInt() ?? 0;
    if (offset < 0 || offset > bytes) offset = 0;

    final raf = await file.open();
    var stalled = 0;
    try {
      while (offset < bytes) {
        await raf.setPosition(offset);
        final chunk = await raf.read(min(_chunkSize, bytes - offset));
        if (chunk.isEmpty) {
          throw const UploadProblem(
            UploadStatus.failed,
            'Video file ended during upload',
          );
        }
        try {
          final res = await _client
              .put(
                base.resolve('/api/uploads/$id/chunks'),
                headers: {
                  ...headers,
                  'Upload-Offset': '$offset',
                  'Content-Type': 'application/octet-stream',
                },
                body: chunk,
              )
              .timeout(const Duration(minutes: 2));
          if (res.statusCode == 204) {
            offset += chunk.length;
            stalled = 0;
            continue;
          }
          if (res.statusCode == 415) throw _rejected(_decode(res.body));
          if (res.statusCode == 507) throw _storageFull();
          if (res.statusCode == 401) throw _notPaired();
          if (res.statusCode == 404 || res.statusCode == 413) {
            throw UploadProblem(
              UploadStatus.failed,
              'Upload rejected (${res.statusCode})',
            );
          }
          // Anything else, for example 409 offset mismatch: ask the server
          // how much it has below.
        } on UploadProblem {
          rethrow;
        } on Exception {
          // Connection reset or timeout: the server may or may not have the
          // chunk, so reconcile rather than guess.
        }

        final s = await _client
            .get(base.resolve('/api/uploads/$id'), headers: headers)
            .timeout(const Duration(seconds: 30));
        if (s.statusCode == 404) {
          throw const UploadProblem(
            UploadStatus.failed,
            'Upload session expired (404)',
          );
        }
        if (s.statusCode == 401) throw _notPaired();
        if (s.statusCode == 507) throw _storageFull();
        if (s.statusCode != 200) {
          throw UploadProblem(
            UploadStatus.waitingNetwork,
            'Unable to reconcile upload progress (${s.statusCode})',
            transient: true,
          );
        }
        final received = _decode(s.body)['received'];
        if (received is! int || received < 0 || received > bytes) {
          throw const UploadProblem(
            UploadStatus.waitingNetwork,
            'Server returned an invalid upload offset',
            transient: true,
          );
        }
        stalled = received > offset ? 0 : stalled + 1;
        offset = received;
        if (stalled >= 3) {
          throw const UploadProblem(
            UploadStatus.waitingNetwork,
            'Upload could not make progress',
            transient: true,
          );
        }
      }
    } finally {
      await raf.close();
    }

    final done = await _client
        .post(base.resolve('/api/uploads/$id/complete'), headers: headers)
        .timeout(const Duration(minutes: 2));
    switch (done.statusCode) {
      case 200 || 201:
        return;
      case 415:
        throw _rejected(_decode(done.body));
      case 401:
        throw _notPaired();
      case 507:
        throw _storageFull();
      case 404:
        throw const UploadProblem(
          UploadStatus.failed,
          'Upload session expired (404)',
        );
      case 422:
        // Checksum mismatch: the server discarded the session.
        throw const _RestartUpload();
      default:
        throw UploadProblem(
          UploadStatus.waitingNetwork,
          'Upload completion failed (${done.statusCode})',
          transient: true,
        );
    }
  }

  UploadProblem _notPaired() => const UploadProblem(
    UploadStatus.notPaired,
    'Not paired: scan the pairing code again',
  );

  UploadProblem _storageFull() => const UploadProblem(
    UploadStatus.storageFull,
    'Server storage is full',
    transient: true,
  );

  UploadProblem _rejected(Map<String, dynamic> body) {
    final reason = body['error'] ?? body['reason'] ?? 'unsupported_media_type';
    return UploadProblem(UploadStatus.rejected, 'Rejected by server: $reason');
  }

  Map<String, dynamic> _decode(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } on FormatException {
      return <String, dynamic>{};
    }
  }
}
