import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/capture_settings.dart';
import '../models/video_item.dart';
import '../services/app_services.dart';
import '../services/launch_controller.dart';
import '../ui/native_preview.dart';
import '../ui/style.dart';
import '../ui/video_thumbnail.dart';
import 'pairing_screen.dart';

/// Launch event (spec section 7): the armed capture screen.
class LaunchEventScreen extends StatefulWidget {
  const LaunchEventScreen({super.key, required this.settings, required this.camera});

  final CaptureSettings settings;
  final CameraSettings camera;

  @override
  State<LaunchEventScreen> createState() => _LaunchEventScreenState();
}

class _LaunchEventScreenState extends State<LaunchEventScreen>
    with SingleTickerProviderStateMixin {
  final _services = AppServices.instance;
  LaunchController? _controller;
  String? _checking = 'Checking Fotoshare…';
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  );

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    WidgetsBinding.instance.addPostFrameCallback((_) => _preflight());
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    _hold.dispose();
    // The controller is not disposed here: a recording may still be
    // rendering after the operator ends the event, and it must finish and
    // queue its video.
    super.dispose();
  }

  /// LE-2: warn before settling when the server is missing.
  Future<void> _preflight() async {
    if (!mounted) return;
    final state = await checkServer(_services).timeout(
      const Duration(seconds: 18),
      onTimeout: () => ServerState.notFound,
    );
    if (!mounted) return;
    if (state == ServerState.connected) {
      await _start();
      return;
    }
    final paired = state != ServerState.notPaired;
    final text = paired
        ? 'Fotoshare server not reachable – videos will be saved on the iPhone and sent when the server is back'
        : 'Not connected to Fotoshare – videos will only be saved on the iPhone';
    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Fotoshare'),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, 'cancel'), child: const Text('Cancel')),
          if (!paired)
            TextButton(onPressed: () => Navigator.pop(context, 'connect'), child: const Text('Connect now')),
          FilledButton(onPressed: () => Navigator.pop(context, 'continue'), child: const Text('Continue')),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'connect') {
      // Once paired, the event starts with the new connection. Either way the
      // operator has already been warned, so the event starts.
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PairingScreen()));
      if (mounted) await _start();
      return;
    }
    if (choice == 'continue') {
      await _start();
    } else {
      Navigator.of(context).pop();
    }
  }

  Future<void> _start() async {
    final controller = LaunchController(
      settings: widget.settings,
      camera: widget.camera,
      store: _services.store,
      uploads: _services.uploads,
      native: _services.native,
    );
    controller.addListener(() {
      if (mounted) setState(() {});
    });
    setState(() {
      _controller = controller;
      _checking = null;
    });
    await controller.start();
  }

  Future<void> _confirmEnd() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('End the event?'),
        content: const Text('The booth stops recording. Videos still uploading keep uploading while the app is open.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep going')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('End event')),
        ],
      ),
    );
    if (ok != true) return;
    await _controller?.endEvent();
    if (mounted) Navigator.of(context).pop();
  }

  void _holdStart() {
    _hold.forward(from: 0).whenComplete(() {
      if (_hold.status == AnimationStatus.completed) {
        _hold.value = 0;
        _confirmEnd();
      }
    });
  }

  void _holdCancel() {
    if (_hold.status != AnimationStatus.completed) _hold.reverse();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    return PopScope(
      canPop: _checking != null,
      child: Scaffold(
        backgroundColor: ink,
        body: SafeArea(
          child: _checking != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_checking!, style: const TextStyle(color: Colors.white70)),
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Cancel'),
                      ),
                    ],
                  ),
                )
              : c == null
                  ? const SizedBox.shrink()
                  : _body(c),
        ),
      ),
    );
  }

  Widget _body(LaunchController c) {
    final uploads = _services.uploads;
    final phase = c.phase;
    final headline = switch (phase) {
      LaunchPhase.settling => 'Step back – ${c.countdown}',
      LaunchPhase.armed => 'Waiting for spin',
      LaunchPhase.recording => 'Recording',
      LaunchPhase.processing => 'Building video…',
      LaunchPhase.saved => 'Saved #${c.lastSaved ?? ''}',
      LaunchPhase.ended => 'Event ended',
    };
    final pending = uploads.pendingCount;
    final failed = uploads.count(UploadStatus.failed) + uploads.count(UploadStatus.rejected);
    final uploaded = uploads.count(UploadStatus.uploaded);
    final connected = uploads.pairing != null;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
          child: Row(children: [
            Expanded(
              child: Text(
                widget.settings.eventName.trim(),
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
              ),
            ),
            const Icon(Icons.circle, color: danger, size: 9),
            const SizedBox(width: 6),
            const Text('LIVE', style: TextStyle(color: Colors.white70, fontSize: 11, letterSpacing: 1)),
          ]),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Center(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  const NativePreview(grid: false),
                  if (phase == LaunchPhase.recording)
                    Positioned(
                      top: 16,
                      right: 16,
                      child: _RecordingRing(seconds: widget.settings.recordingSeconds),
                    ),
                  if (phase == LaunchPhase.saved && c.lastItem?.finalPath != null)
                    Positioned(
                      bottom: 16,
                      left: 16,
                      child: _Thumbnail(path: c.lastItem!.finalPath!),
                    ),
                ],
              ),
            ),
          ),
        ),
        Text(headline,
            style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -.5)),
        const SizedBox(height: 4),
        Text('Captured this session: ${c.recordings}',
            style: const TextStyle(color: dim, fontSize: 13)),
        if (c.message != null || c.cameraError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Text(c.cameraError ?? c.message!,
                textAlign: TextAlign.center, style: const TextStyle(color: Color(0xFFFFD27A), fontSize: 13)),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Text(
            connected
                ? 'Uploaded $uploaded · Waiting $pending · Failed $failed'
                : 'Not connected to Fotoshare',
            style: const TextStyle(color: dim, fontSize: 13),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
          child: Row(children: [
            Expanded(
              child: SizedBox(
                height: 56,
                child: FilledButton(
                  onPressed: phase == LaunchPhase.armed && !c.ending ? c.recordNow : null,
                  style: limeButton(),
                  child: const Text('Record now', style: TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
            ),
            const SizedBox(width: 12),
            _HoldToEnd(
              controller: _hold,
              onDown: _holdStart,
              onUp: _holdCancel,
            ),
          ]),
        ),
      ],
    );
  }
}

/// A red ring that fills while the clip records (LE-6).
class _RecordingRing extends StatefulWidget {
  const _RecordingRing({required this.seconds});

  final double seconds;

  @override
  State<_RecordingRing> createState() => _RecordingRingState();
}

class _RecordingRingState extends State<_RecordingRing> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: (widget.seconds * 1000).round()),
  )..forward();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 46,
        height: 46,
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) => Stack(
            alignment: Alignment.center,
            children: [
              CircularProgressIndicator(
                value: _c.value,
                color: danger,
                backgroundColor: Colors.white24,
                strokeWidth: 4,
              ),
              const Icon(Icons.fiber_manual_record, color: danger, size: 14),
            ],
          ),
        ),
      );
}

class _Thumbnail extends StatelessWidget {
  const _Thumbnail({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) => Container(
        width: 64,
        height: 114,
        decoration: BoxDecoration(
          color: panel,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white24),
        ),
        clipBehavior: Clip.antiAlias,
        child: VideoThumbnail(path: path),
      );
}

/// "Hold 2 s to end": the ring fills while the operator holds it (LE-10).
class _HoldToEnd extends StatelessWidget {
  const _HoldToEnd({required this.controller, required this.onDown, required this.onUp});

  final AnimationController controller;
  final VoidCallback onDown;
  final VoidCallback onUp;

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (_) => onDown(),
        onPointerUp: (_) => onUp(),
        onPointerCancel: (_) => onUp(),
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, _) => Container(
            width: 120,
            height: 56,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: panel,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: danger.withValues(alpha: .6)),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        widthFactor: controller.value,
                        heightFactor: 1,
                        child: Container(color: danger.withValues(alpha: .35)),
                      ),
                    ),
                  ),
                ),
                const Text('Hold: end', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
              ],
            ),
          ),
        ),
      );
}
