import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/video_item.dart';
import '../services/app_services.dart';
import '../services/launch_controller.dart';
import '../ui/native_preview.dart';
import '../ui/style.dart';
import 'gallery_screen.dart';
import 'pairing_screen.dart';
import 'video_viewer_screen.dart';

/// Launch event (spec section 7 and v2 sections 3 to 5): the armed capture
/// screen. It shows the running event. Back leaves without ending it.
class LaunchEventScreen extends StatefulWidget {
  const LaunchEventScreen({super.key, required this.isNew});

  /// True to launch a new event after the pre-flight check (LE-2). False to
  /// resume the event that is already running (NAV-4).
  final bool isNew;

  @override
  State<LaunchEventScreen> createState() => _LaunchEventScreenState();
}

class _LaunchEventScreenState extends State<LaunchEventScreen>
    with SingleTickerProviderStateMixin {
  final _services = AppServices.instance;
  LaunchController get _session => _services.session;
  bool _checking = true;
  bool _showingReview = false;
  bool _showingGallery = false;
  bool _closed = false;
  late final AnimationController _hold = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  );

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable();
    _session.addListener(_onSession);
    WidgetsBinding.instance.addPostFrameCallback((_) => _begin());
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    _session.removeListener(_onSession);
    _hold.dispose();
    // Leaving the screen keeps the event running, paused (NAV-1 and NAV-2).
    if (!_closed && _session.running) unawaited(_session.pause());
    super.dispose();
  }

  Future<void> _begin() async {
    if (!mounted) return;
    if (!widget.isNew) {
      setState(() => _checking = false);
      await _session.resume();
      return;
    }
    await _preflight();
  }

  /// Opens the review after each video (PV-1), and leaves the screen when the
  /// event has ended.
  void _onSession() {
    if (!mounted || _closed) return;
    final item = _session.reviewItem;
    if (_session.phase == LaunchPhase.review && item != null && !_showingReview) {
      unawaited(_review(item));
    }
    if (_session.phase == LaunchPhase.ended && !_session.running) {
      _close();
    }
  }

  Future<void> _review(VideoItem item) async {
    _showingReview = true;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => VideoViewerScreen(
        eventId: item.eventId,
        initialMediaId: item.mediaId,
        review: true,
      ),
    ));
    _showingReview = false;
    // Back from review settles the booth again (PV-4).
    await _session.finishReview();
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    if (mounted) Navigator.of(context).pop();
  }

  /// LE-2: warn before settling when the server is missing, then start.
  Future<void> _preflight() async {
    final state = await checkServer(_services).timeout(
      const Duration(seconds: 18),
      onTimeout: () => ServerState.notFound,
    );
    if (!mounted) return;
    if (state == ServerState.connected) {
      await _startEvent();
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
      // The operator has been warned; the event starts with the new pairing.
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PairingScreen()));
      if (mounted) await _startEvent();
      return;
    }
    if (choice == 'continue') {
      await _startEvent();
    } else {
      _closed = true;
      Navigator.of(context).pop();
    }
  }

  Future<void> _startEvent() async {
    final name = _services.store.loadCaptureSettings()?.eventName ?? '';
    setState(() => _checking = false);
    await _session.start(name);
  }

  Future<void> _gallery() async {
    if (_showingGallery) return;
    _showingGallery = true;
    try {
      await _session.pause();
      if (!mounted || _closed) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => GalleryScreen(eventId: _session.event?.id),
      ));
      if (mounted && !_closed) await _session.resume();
    } finally {
      _showingGallery = false;
    }
  }

  Future<void> _confirmEnd() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('End the event?'),
        content: const Text(
          'The booth stops recording for good. Videos still uploading keep uploading while the app is open.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep going')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('End event')),
        ],
      ),
    );
    if (ok != true) return;
    await _session.endEvent();
    if (mounted && !_session.running) _close();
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
    return ListenableBuilder(
      listenable: _session,
      builder: (context, _) => PopScope(
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop || _closed) return;
          _closed = true;
          unawaited(_session.pause());
        },
        child: Scaffold(
          backgroundColor: ink,
          body: SafeArea(
            child: _checking
                ? const Center(
                    child: Text('Checking Fotoshare…', style: TextStyle(color: Colors.white70)),
                  )
                : _body(),
          ),
        ),
      ),
    );
  }

  Widget _body() {
    final session = _session;
    final phase = session.phase;
    final name = session.event?.name ?? '';
    final headline = switch (phase) {
      LaunchPhase.settling => 'Step back – ${session.countdown}',
      LaunchPhase.armed => 'Waiting for spin',
      LaunchPhase.recording => 'Recording',
      LaunchPhase.processing => 'Building video…',
      LaunchPhase.review => 'Reviewing video',
      LaunchPhase.paused => 'Paused',
      LaunchPhase.ended => 'Event ended',
    };
    final uploads = _services.uploads;
    final pending = uploads.pendingCount;
    final failed = uploads.count(UploadStatus.failed) + uploads.count(UploadStatus.rejected);
    final uploaded = uploads.count(UploadStatus.uploaded);
    final connected = uploads.pairing != null;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 12, 0),
          child: Row(children: [
            IconButton(
              tooltip: 'Back (the event keeps running)',
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.arrow_back, color: Colors.white),
            ),
            Expanded(
              child: Text(
                name,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
              ),
            ),
            const Icon(Icons.circle, color: danger, size: 9),
            const SizedBox(width: 6),
            const Text('LIVE', style: TextStyle(color: Colors.white70, fontSize: 11, letterSpacing: 1)),
            IconButton(
              tooltip: 'Gallery',
              onPressed: _gallery,
              icon: const Icon(Icons.photo_library_outlined, color: Colors.white),
            ),
          ]),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Center(
              child: Stack(
                alignment: Alignment.center,
                children: [
                  const NativePreview(grid: false),
                  if (phase == LaunchPhase.recording)
                    Positioned(
                      top: 16,
                      right: 16,
                      child: _RecordingRing(seconds: _recordingSeconds()),
                    ),
                  if (phase == LaunchPhase.recording && session.flashOn)
                    const Positioned(
                      top: 16,
                      left: 16,
                      child: _Pill(icon: Icons.flash_on, text: 'FLASH ON', color: lime),
                    ),
                ],
              ),
            ),
          ),
        ),
        Text(headline,
            style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -.5)),
        const SizedBox(height: 4),
        Text('Captured this event: ${session.captured}', style: const TextStyle(color: dim, fontSize: 13)),
        if (session.flashUnavailable)
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Text('Flash unavailable – recording without light',
                textAlign: TextAlign.center, style: TextStyle(color: Color(0xFFFFD27A), fontSize: 13)),
          ),
        if (session.cameraError != null || session.message != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
            child: Text(
              session.cameraError ?? session.message!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFFFFD27A), fontSize: 13),
            ),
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
                  onPressed: phase == LaunchPhase.armed && !session.ending ? session.recordNow : null,
                  style: limeButton(),
                  child: const Text('Record now', style: TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
            ),
            const SizedBox(width: 12),
            _HoldToEnd(controller: _hold, onDown: _holdStart, onUp: _holdCancel),
          ]),
        ),
      ],
    );
  }

  double _recordingSeconds() {
    final settings = _services.store.loadCaptureSettings();
    return settings?.recordingSeconds ?? 8.5;
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.text, required this.color});

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: color, size: 14),
          const SizedBox(width: 6),
          Text(text, style: TextStyle(color: color, fontSize: 10, letterSpacing: 1.1, fontWeight: FontWeight.w800)),
        ]),
      );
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

/// "Hold: end" fills while the operator holds it, for two seconds (LE-10).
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
                const Text('Hold: end',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13)),
              ],
            ),
          ),
        ),
      );
}
