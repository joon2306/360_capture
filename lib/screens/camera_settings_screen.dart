import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/capture_settings.dart';
import '../services/app_services.dart';
import '../services/booth_native.dart';
import '../ui/native_preview.dart';
import '../ui/style.dart';

/// Camera settings (spec section 4): frame the back camera before the event.
class CameraSettingsScreen extends StatefulWidget {
  const CameraSettingsScreen({super.key});

  @override
  State<CameraSettingsScreen> createState() => _CameraSettingsScreenState();
}

class _CameraSettingsScreenState extends State<CameraSettingsScreen> {
  final _services = AppServices.instance;
  late CameraSettings _camera;
  CaptureSettings? _capture;
  bool _showOverlay = false;
  bool _wideAvailable = false;
  double _minZoom = 1;
  double _maxZoom = 1;
  double _zoom = 1;
  String? _error;
  bool _starting = true;

  /// Preview frame rate; the recording rate is set when the event launches.
  static const _previewFps = 30;

  @override
  void initState() {
    super.initState();
    _camera = _services.store.loadCameraSettings();
    _capture = _services.store.loadCaptureSettings();
    _zoom = _camera.zoom;
    WakelockPlus.enable();
    _start();
  }

  Future<void> _start() async {
    if (!BoothNative.supported) {
      setState(() {
        _starting = false;
      });
      return;
    }
    try {
      await _configure(_camera.lens, _zoom);
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'The camera could not start: $error');
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _configure(CameraLens lens, double zoom) async {
    final info = await _services.native.configureCamera(
      lens: lens,
      zoom: zoom,
      captureFps: _previewFps,
    );
    if (!mounted) return;
    setState(() {
      _wideAvailable = info.wideAvailable;
      _minZoom = info.minZoom;
      _maxZoom = info.maxZoom < info.minZoom ? info.minZoom : info.maxZoom;
      _zoom = zoom.clamp(_minZoom, _maxZoom).toDouble();
      // Without an ultra-wide lens the native side uses the standard lens, so
      // show that rather than claim a wide view (CS-2).
      final actual = lens == CameraLens.wide && !info.wideAvailable
          ? CameraLens.standard
          : lens;
      _camera = _camera.copyWith(lens: actual, zoom: _zoom);
    });
  }

  Future<void> _chooseLens(CameraLens lens) async {
    if (lens == CameraLens.wide && !_wideAvailable) return;
    if (lens == _camera.lens) return;
    // Standard always starts at 1× so the view is the usual main-lens view.
    final zoom = lens == CameraLens.standard ? 1.0 : _minZoom;
    setState(() => _camera = _camera.copyWith(lens: lens));
    try {
      await _configure(lens, zoom);
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'Could not switch lens: $error');
    }
  }

  Future<void> _setZoom(double value) async {
    setState(() => _zoom = value);
    if (!BoothNative.supported) return;
    try {
      await _services.native.setZoom(value);
    } on Object {
      // The slider keeps its value; the next lens change reapplies it.
    }
  }

  /// Lights the torch at the saved brightness for two seconds, so the operator
  /// can check the light on the guests while framing (FL-5).
  Future<void> _testFlash() async {
    final brightness =
        _services.store.loadCaptureSettings()?.flashBrightness ?? defaultFlashBrightness;
    var lit = false;
    try {
      lit = await _services.native.testFlash(level: brightness, seconds: 2);
    } on Object {
      lit = false;
    }
    if (!lit && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Flash unavailable – the torch could not be turned on')),
      );
    }
  }

  Future<void> _done() async {
    await _services.store.saveCameraSettings(_camera.copyWith(zoom: _zoom));
    await _stopCamera();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _stopCamera() async {
    if (!BoothNative.supported) return;
    try {
      await _services.native.stopCamera();
    } on Object {
      // Nothing to stop.
    }
  }

  @override
  void dispose() {
    WakelockPlus.disable();
    _stopCamera();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final overlay = _capture?.overlayPath;
    return Scaffold(
      backgroundColor: ink,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
              child: Row(children: [
                IconButton(
                  onPressed: () async {
                    await _stopCamera();
                    if (context.mounted) Navigator.of(context).pop();
                  },
                  icon: const Icon(Icons.arrow_back, color: Colors.white),
                ),
                const SizedBox(width: 4),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Camera settings',
                          style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                      SizedBox(height: 2),
                      Text('LIVE PREVIEW',
                          style: TextStyle(color: dim, fontSize: 10, letterSpacing: 1.5, fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
                const Icon(Icons.circle, color: danger, size: 9),
                const SizedBox(width: 7),
                const Text('LIVE', style: TextStyle(color: Colors.white70, fontSize: 11, letterSpacing: 1)),
              ]),
            ),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: _starting
                      ? const CircularProgressIndicator(color: lime)
                      : Stack(
                          alignment: Alignment.center,
                          children: [
                            NativePreview(overlayPath: _showOverlay ? overlay : null),
                            Positioned(
                              left: 16,
                              top: 16,
                              child: _Badge(_camera.lens == CameraLens.wide ? 'WIDE ANGLE' : 'STANDARD'),
                            ),
                            if (_error != null)
                              Positioned(
                                left: 16,
                                right: 16,
                                bottom: 16,
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  color: Colors.black54,
                                  child: Text(_error!, style: const TextStyle(color: Colors.white)),
                                ),
                              ),
                          ],
                        ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 14, 22, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (overlay != null)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      activeThumbColor: lime,
                      title: const Text('Show overlay', style: TextStyle(color: Colors.white)),
                      subtitle: const Text('Check that faces avoid the title and frame',
                          style: TextStyle(color: dim, fontSize: 12)),
                      value: _showOverlay,
                      onChanged: (v) => setState(() => _showOverlay = v),
                    ),
                  const Text('FIELD OF VIEW',
                      style: TextStyle(color: dim, fontSize: 10, letterSpacing: 1.6, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(
                      child: _LensChoice(
                        title: 'Wide angle',
                        subtitle: _wideAvailable ? 'More in the frame' : 'Not on this camera',
                        selected: _camera.lens == CameraLens.wide,
                        enabled: _wideAvailable,
                        onTap: () => _chooseLens(CameraLens.wide),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _LensChoice(
                        title: 'Standard',
                        subtitle: 'Main camera view',
                        selected: _camera.lens == CameraLens.standard,
                        enabled: true,
                        onTap: () => _chooseLens(CameraLens.standard),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  if (_maxZoom > _minZoom)
                    Row(children: [
                      const Icon(Icons.remove, color: Colors.white70, size: 18),
                      Expanded(
                        child: Slider(
                          value: _zoom.clamp(_minZoom, _maxZoom).toDouble(),
                          min: _minZoom,
                          max: _maxZoom,
                          activeColor: lime,
                          inactiveColor: Colors.white24,
                          onChanged: _setZoom,
                        ),
                      ),
                      const Icon(Icons.add, color: Colors.white70, size: 18),
                    ]),
                  Text(
                    'Frame ${formatMultiple(_zoom)}× · ${_camera.lensLabel}',
                    style: const TextStyle(color: dim, fontSize: 12),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 48,
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: BoothNative.supported ? _testFlash : null,
                      icon: const Icon(Icons.flash_on, color: lime),
                      label: const Text('Test flash', style: TextStyle(color: Colors.white)),
                      style: OutlinedButton.styleFrom(side: const BorderSide(color: Colors.white24)),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 56,
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _done,
                      style: limeButton(),
                      child: const Text('Done', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: .42), borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.wifi_tethering, color: lime, size: 14),
          const SizedBox(width: 6),
          Text(text,
              style: const TextStyle(color: Colors.white, fontSize: 10, letterSpacing: 1.1, fontWeight: FontWeight.w700)),
        ]),
      );
}

class _LensChoice extends StatelessWidget {
  const _LensChoice({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(15),
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFF2B3B35) : panel,
            borderRadius: BorderRadius.circular(15),
            border: Border.all(color: selected ? lime : Colors.white12),
          ),
          child: Row(children: [
            Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off,
                color: selected ? lime : Colors.white54, size: 19),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          color: enabled ? Colors.white : Colors.white38,
                          fontWeight: FontWeight.w700,
                          fontSize: 13)),
                  const SizedBox(height: 3),
                  Text(subtitle,
                      style: TextStyle(color: enabled ? Colors.white54 : Colors.white30, fontSize: 10),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ]),
        ),
      );
}
