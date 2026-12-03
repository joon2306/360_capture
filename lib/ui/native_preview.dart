import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/booth_native.dart';
import 'style.dart';

/// The live camera image from the native session, in the 9:16 frame of the
/// final video (CS-3, CS-8). The optional [overlayPath] is drawn on top, for
/// checking the frame artwork against the guests (CS-4).
class NativePreview extends StatelessWidget {
  const NativePreview({super.key, this.overlayPath, this.grid = true});

  final String? overlayPath;
  final bool grid;

  @override
  Widget build(BuildContext context) {
    final body = BoothNative.supported
        ? UiKitView(
            viewType: BoothNative.previewViewType,
            creationParams: null,
            creationParamsCodec: const StandardMessageCodec(),
          )
        : const Center(
            child: Padding(
              padding: EdgeInsets.all(28),
              child: Text(
                'The live camera preview runs on the booth iPhone.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70),
              ),
            ),
          );
    return AspectRatio(
      aspectRatio: 9 / 16,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Container(
          color: panel,
          child: Stack(
            fit: StackFit.expand,
            children: [
              body,
              if (grid) IgnorePointer(child: CustomPaint(painter: GridPainter())),
              if (overlayPath != null && File(overlayPath!).existsSync())
                IgnorePointer(
                  child: Image.file(
                    File(overlayPath!),
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

