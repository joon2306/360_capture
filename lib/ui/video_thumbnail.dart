import 'dart:io';

import 'package:flutter/material.dart';

import '../services/booth_native.dart';

final Map<String, Future<String?>> _generated = {};

/// A first frame for the gallery and the review screen (v2 section 7). A stored
/// JPEG is shown as it is. A video file without a JPEG gets its first frame
/// made natively once and cached. Falls back to an icon when nothing can be
/// shown, for example when the file is gone or on Android.
class VideoThumbnail extends StatelessWidget {
  const VideoThumbnail({super.key, required this.path, this.fit = BoxFit.cover});

  final String? path;
  final BoxFit fit;

  Future<String?> _jpeg(String source) {
    if (source.toLowerCase().endsWith('.jpg')) return Future.value(source);
    if (!File(source).existsSync() || !BoothNative.supported) {
      return Future.value(null);
    }
    return _generated.putIfAbsent(source, () async {
      try {
        return await BoothNative.instance.thumbnail(source);
      } on Object {
        return null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final source = path;
    return FutureBuilder<String?>(
      future: source == null ? Future.value(null) : _jpeg(source),
      builder: (context, snapshot) {
        final jpeg = snapshot.data;
        if (jpeg != null && File(jpeg).existsSync()) {
          return Image.file(File(jpeg), fit: fit, gaplessPlayback: true);
        }
        return const Center(
          child: Icon(Icons.movie_outlined, color: Colors.white54),
        );
      },
    );
  }
}
