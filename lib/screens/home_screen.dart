import 'package:flutter/material.dart';

import '../models/capture_settings.dart';
import '../models/render_plan.dart';
import '../services/app_services.dart';
import '../services/launch_controller.dart';
import '../ui/style.dart';
import 'capture_settings_screen.dart';
import 'camera_settings_screen.dart';
import 'gallery_screen.dart';
import 'launch_event_screen.dart';

/// The Home screen: three buttons and a summary of the saved setup (spec 3).
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _services = AppServices.instance;
  CaptureSettings? _capture;
  CameraSettings _camera = const CameraSettings();
  ServerState? _server;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() {
      _capture = _services.store.loadCaptureSettings();
      _camera = _services.store.loadCameraSettings();
    });
    final state = await checkServer(_services);
    if (mounted) setState(() => _server = state);
  }

  Future<void> _open(Widget screen) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    if (mounted) await _reload();
  }

  bool get _canLaunch {
    final c = _capture;
    return c != null && c.eventName.trim().isNotEmpty && c.isValid;
  }

  /// Opens the Launch event screen for a new event, or resumes the running one
  /// (NAV-4). Resuming skips the pre-flight check.
  Future<void> _launchOrResume(bool running) async {
    await _open(LaunchEventScreen(isNew: !running));
  }

  @override
  Widget build(BuildContext context) {
    final session = _services.session;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => _scaffold(context, session),
    );
  }

  Widget _scaffold(BuildContext context, LaunchController session) {
    final running = session.running;
    final runningEvent = session.event;
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(color: ink, borderRadius: BorderRadius.circular(14)),
                  child: const Icon(Icons.threesixty, color: lime),
                ),
                const SizedBox(width: 12),
                const Text('BOOTH / 360',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 1.4, color: ink)),
                const Spacer(),
              ]),
              const SizedBox(height: 24),
              const Text('Ready for your\nclose-up?',
                  style: TextStyle(fontSize: 34, height: 1.08, fontWeight: FontWeight.w700, letterSpacing: -1.2, color: ink)),
              const SizedBox(height: 18),
              if (running && runningEvent != null)
                _RunningBanner(
                  name: runningEvent.name,
                  count: session.captured,
                  onResume: () => _launchOrResume(true),
                ),
              const SizedBox(height: 14),
              _SummaryCard(
                capture: _capture,
                camera: _camera,
                server: _server,
                runningName: runningEvent?.name,
              ),
              const Spacer(),
              _HomeButton(
                label: 'Camera settings',
                icon: Icons.tune_rounded,
                filled: false,
                onPressed: () => _open(const CameraSettingsScreen()),
              ),
              const SizedBox(height: 10),
              _HomeButton(
                label: 'Capture settings',
                icon: Icons.movie_filter_outlined,
                filled: false,
                onPressed: () => _open(const CaptureSettingsScreen()),
              ),
              const SizedBox(height: 10),
              _HomeButton(
                label: running ? 'Resume event' : 'Launch event',
                icon: running ? Icons.play_arrow_rounded : Icons.play_circle_outline,
                filled: true,
                onPressed: running
                    ? () => _launchOrResume(true)
                    : _canLaunch
                        ? () => _launchOrResume(false)
                        : null,
              ),
              const SizedBox(height: 10),
              _HomeButton(
                label: 'Gallery',
                icon: Icons.photo_library_outlined,
                filled: false,
                onPressed: () => _open(const GalleryScreen()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HomeButton extends StatelessWidget {
  const _HomeButton({
    required this.label,
    required this.icon,
    required this.filled,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final bool filled;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final child = Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700));
    return SizedBox(
      width: double.infinity,
      height: 58,
      child: filled
          ? FilledButton.icon(onPressed: onPressed, icon: Icon(icon), label: child, style: inkButton())
          : OutlinedButton.icon(onPressed: onPressed, icon: Icon(icon), label: child),
    );
  }
}

/// Shown while an event is running, paused or not (NAV-3).
class _RunningBanner extends StatelessWidget {
  const _RunningBanner({required this.name, required this.count, required this.onResume});

  final String name;
  final int count;
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) => Material(
        color: ink,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onResume,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
            child: Row(children: [
              const Icon(Icons.fiber_manual_record, color: danger, size: 12),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Event running: $name · $count video${count == 1 ? '' : 's'}',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                ),
              ),
              TextButton(
                onPressed: onResume,
                child: const Text('Resume', style: TextStyle(color: lime, fontWeight: FontWeight.w800)),
              ),
            ]),
          ),
        ),
      );
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.capture,
    required this.camera,
    required this.server,
    this.runningName,
  });

  final CaptureSettings? capture;
  final CameraSettings camera;
  final ServerState? server;

  /// The locked name of the running event, if any (NAV-5).
  final String? runningName;

  String get _serverText => switch (server) {
        ServerState.connected => 'Connected',
        ServerState.notFound => 'Server not found',
        ServerState.notPaired => 'Not connected',
        null => 'Checking…',
      };

  @override
  Widget build(BuildContext context) {
    final c = capture;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE8EAE4)),
      ),
      child: c == null
          ? const Text('Set up capture settings to launch an event',
              style: TextStyle(color: muted, fontWeight: FontWeight.w600))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (runningName ?? c.eventName).trim().isEmpty
                      ? 'No event name'
                      : (runningName ?? c.eventName).trim(),
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: ink)),
                const SizedBox(height: 10),
                _Line('Final video', '${formatMultiple(double.parse(buildRenderPlan(c).seconds.toStringAsFixed(2)))} s'),
                _Line('Overlay', c.overlayName ?? 'None'),
                _Line('Music', c.musicName ?? 'None'),
                _Line('Lens', '${camera.lensLabel}, zoom ${formatMultiple(camera.zoom)}×'),
                _Line('Fotoshare', _serverText),
                if (!c.isValid)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Capture settings need attention before launch',
                        style: TextStyle(color: Color(0xFFB3412F), fontSize: 13)),
                  ),
              ],
            ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          SizedBox(width: 92, child: Text(label, style: const TextStyle(color: muted, fontSize: 13))),
          Expanded(
            child: Text(value,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: ink, fontWeight: FontWeight.w600, fontSize: 13)),
          ),
        ]),
      );
}
