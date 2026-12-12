import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/capture_settings.dart';
import '../models/render_plan.dart';
import '../services/app_services.dart';
import '../services/app_store.dart';
import '../services/booth_native.dart';
import '../ui/native_preview.dart';
import '../ui/style.dart';

/// Camera settings (spec section 4, v3 UW-1, FRAM-1, FRAM-2): frame the
/// Ultra Wide back camera before the event.
class CameraSettingsScreen extends StatefulWidget {
  const CameraSettingsScreen({
    super.key,
    this.store,
    this.native,
    this.nativeSupported,
  });

  final AppStore? store;
  final BoothNative? native;
  final bool? nativeSupported;

  @override
  State<CameraSettingsScreen> createState() => _CameraSettingsScreenState();
}

class _CameraSettingsScreenState extends State<CameraSettingsScreen> {
  late final AppStore _store = widget.store ?? AppServices.instance.store;
  late final BoothNative _native = widget.native ?? AppServices.instance.native;
  late final bool _nativeSupported =
      widget.nativeSupported ?? BoothNative.supported;

  late CameraSettings _camera;
  CaptureSettings? _capture;
  CameraInfo? _info;
  bool _showOverlay = false;
  bool _showSafeFrame = true;
  double _minZoom = 1;
  double _maxZoom = 1;
  double _zoom = 1;
  String? _error;
  bool _starting = true;

  int get _targetFps => captureFpsFor(
        (_capture ?? CaptureSettings.templateDefaults()).slowestSpeed,
      );

  @override
  void initState() {
    super.initState();
    _camera = _store.loadCameraSettings();
    _capture = _store.loadCaptureSettings();
    _zoom = _camera.zoom;
    _setWakelock(true);
    _start();
  }

  Future<void> _setWakelock(bool enabled) async {
    try {
      if (enabled) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } on Object {
      // Desktop / test environments may not register wakelock_plus.
    }
  }

  Future<void> _start() async {
    if (!_nativeSupported) {
      setState(() {
        _starting = false;
      });
      return;
    }
    try {
      await _configure(_zoom);
    } on Object catch (error) {
      if (mounted) setState(() => _error = 'The camera could not start: $error');
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _configure(double zoom) async {
    final info = await _native.configureCamera(
      lens: CameraLens.wide,
      zoom: zoom,
      captureFps: _targetFps,
    );
    if (!mounted) return;
    setState(() {
      _info = info;
      _minZoom = info.minZoom;
      _maxZoom = info.maxZoom < info.minZoom ? info.minZoom : info.maxZoom;
      _zoom = zoom.clamp(_minZoom, _maxZoom).toDouble();
      _camera = _camera.copyWith(lens: CameraLens.wide, zoom: _zoom);
    });
  }

  Future<void> _setZoom(double value) async {
    setState(() => _zoom = value);
    if (!_nativeSupported) return;
    try {
      await _native.setZoom(value);
    } on Object {
      // The slider keeps its value.
    }
  }

  /// Lights the torch at the saved brightness for two seconds, so the operator
  /// can check the light on the guests while framing (FL-5).
  Future<void> _testFlash() async {
    final brightness =
        _store.loadCaptureSettings()?.flashBrightness ?? defaultFlashBrightness;
    var lit = false;
    try {
      lit = await _native.testFlash(level: brightness, seconds: 2);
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
    await _store.saveCameraSettings(_camera.copyWith(zoom: _zoom));
    await _stopCamera();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _stopCamera() async {
    if (!_nativeSupported) return;
    try {
      await _native.stopCamera();
    } on Object {
      // Nothing to stop.
    }
  }

  @override
  void dispose() {
    _setWakelock(false);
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
                            if (_showSafeFrame)
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: FractionallySizedBox(
                                    key: const Key('stabilized-safe-frame-guide'),
                                    widthFactor: 0.8,
                                    heightFactor: 0.8,
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        border: Border.all(
                                          color: Colors.white.withValues(alpha: 0.45),
                                          width: 1.5,
                                        ),
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            Positioned(
                              left: 16,
                              top: 16,
                              child: _StatusBadge(
                                stabilizationMode: _info?.stabilizationMode ?? 'off',
                                fps: (_info?.actualFps ?? 0) > 0
                                    ? _info!.actualFps
                                    : _targetFps,
                              ),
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
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    activeThumbColor: lime,
                    title: const Text('Stabilized safe-frame guide', style: TextStyle(color: Colors.white)),
                    subtitle: const Text('Shows the ~10% stabilization crop',
                        style: TextStyle(color: dim, fontSize: 12)),
                    value: _showSafeFrame,
                    onChanged: (v) => setState(() => _showSafeFrame = v),
                  ),
                  const SizedBox(height: 4),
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
                      onPressed: _nativeSupported ? _testFlash : null,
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

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.stabilizationMode, required this.fps});

  final String stabilizationMode;
  final int fps;

  @override
  Widget build(BuildContext context) {
    final (label, dotColor) = switch (stabilizationMode) {
      'cinematicExtendedEnhanced' || 'cinematicExtended' => (
        'Enhanced Stabilization',
        lime,
      ),
      'cinematic' || 'standard' => ('Standard Stabilization', Colors.amber),
      _ => ('Stabilization Off', danger),
    };
    return Container(
      key: const Key('camera-status-badge'),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle, color: dotColor, size: 9),
          const SizedBox(width: 6),
          Text(
            'Ultra Wide · $fps fps · $label',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 10,
              letterSpacing: 0.6,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
