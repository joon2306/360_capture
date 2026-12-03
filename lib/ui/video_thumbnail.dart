import 'dart:io';

import 'package:flutter/material.dart';

import '../services/booth_native.dart';

final Map<String, Future<String?>> _thumbnails = {};

/// The first frame of a finished video, made natively as a JPEG (LE-8,
/// UP-8). Falls back to an icon when there is no frame to show, for example
/// when the video file has been removed or on a platform without the camera.
class VideoThumbnail extends StatelessWidget {
  const VideoThumbnail({super.key, required this.path, this.width, this.height});

  final String path;
  final double? width;
  final double? height;

  Future<String?> _load() {
    if (!File(path).existsSync() || !BoothNative.supported) {
      return Future.value(null);
    }
    return _thumbnails.putIfAbsent(path, () async {
      try {
        return await BoothNative.instance.thumbnail(path);
      } on Object {
        return null;
      }
    });
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: width,
        height: height,
        child: FutureBuilder<String?>(
          future: _load(),
          builder: (context, snapshot) {
            final jpeg = snapshot.data;
            if (jpeg != null && File(jpeg).existsSync()) {
              return Image.file(File(jpeg), fit: BoxFit.cover, gaplessPlayback: true);
            }
            return const Center(child: Icon(Icons.movie_outlined, color: Colors.white54));
          },
        ),
      );
}

/// Lets the Event videos list show a fresh frame after a retry.
void forgetThumbnail(String path) => _thumbnails.remove(path);
