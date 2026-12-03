import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../models/capture_settings.dart';
import '../models/render_plan.dart';
import '../services/app_services.dart';
import '../services/fotoshare_api.dart';
import '../ui/style.dart';
import '../util.dart';
import 'camera_settings_screen.dart';
import 'pairing_screen.dart';

/// Capture settings (spec section 5): event, speed effects, reverse, overlay,
/// music, motion start and the Fotoshare connection.
class CaptureSettingsScreen extends StatefulWidget {
  const CaptureSettingsScreen({super.key});

  @override
  State<CaptureSettingsScreen> createState() => _CaptureSettingsScreenState();
}

class _CaptureSettingsScreenState extends State<CaptureSettingsScreen> {
  final _services = AppServices.instance;
  late CaptureSettings _draft;
  late final TextEditingController _name;
  late final TextEditingController _start;
  final _player = AudioPlayer();
  Timer? _previewStop;
  double? _songSeconds;
  CameraSettings _camera = const CameraSettings();
  Pairing? _pairing;
  String? _error;
  String? _overlayError;
  bool _previewing = false;

  @override
  void initState() {
    super.initState();
    _draft = _services.store.loadCaptureSettings() ??
        CaptureSettings.templateDefaults();
    // While an event runs its name is locked, so its videos stay in one album
    // and one server folder (NAV-5).
    final running = _services.session.event;
    if (running != null) {
      _draft = _draft.copyWith(eventName: running.name);
    }
    _name = TextEditingController(text: _draft.eventName);
    _start = TextEditingController(text: formatMinutesSeconds(_draft.musicStartSeconds));
    _camera = _services.store.loadCameraSettings();
    _loadPairing();
    _loadSongLength();
  }

  Future<void> _loadPairing() async {
    final pairing = await _services.store.loadPairing();
    if (mounted) setState(() => _pairing = pairing);
  }

  Future<void> _loadSongLength() async {
    final path = _draft.musicPath;
    if (path == null) return;
    try {
      final duration = await _player.setFilePath(path);
      if (mounted && duration != null) {
        setState(() => _songSeconds = duration.inMilliseconds / 1000);
      }
    } on Object {
      // The file may be gone; the warning simply stays off.
    }
  }

  @override
  void dispose() {
    _previewStop?.cancel();
    _player.dispose();
    _name.dispose();
    _start.dispose();
    super.dispose();
  }

  void _update(CaptureSettings next) => setState(() {
        _draft = next;
        _error = null;
      });

  // -- Event and speed effects -------------------------------------------

  void _setSegment(int index, Segment segment) {
    final segments = [..._draft.segments]..[index] = segment;
    _update(_draft.copyWith(segments: segments));
  }

  void _addSegment() {
    if (_draft.segments.length >= maxSegments) return;
    _update(_draft.copyWith(segments: [
      ..._draft.segments,
      const Segment(seconds: 1.0, speed: 1.0, rewindSpeed: 1.0),
    ]));
  }

  void _removeSegment(int index) {
    if (_draft.segments.length <= minSegments) return;
    final segments = [..._draft.segments]..removeAt(index);
    _update(_draft.copyWith(segments: segments));
  }

  void _moveSegment(int index, int by) {
    final target = index + by;
    if (target < 0 || target >= _draft.segments.length) return;
    final segments = [..._draft.segments];
    final moved = segments.removeAt(index);
    segments.insert(target, moved);
    _update(_draft.copyWith(segments: segments));
  }

  // -- Overlay ------------------------------------------------------------

  Future<void> _pickOverlay() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png'],
    );
    final path = files.firstOrNull?.path;
    if (path == null) return;
    final source = File(path);
    final size = await _pngSize(source);
    if (size == null || (size.width / size.height - 9 / 16).abs() > 0.01) {
      setState(() => _overlayError =
          'Overlay must be portrait 9:16 (1080 × 1920 recommended)');
      return;
    }
    final copy = await _services.store.importOverlay(source);
    setState(() => _overlayError = null);
    _update(_draft.copyWith(overlayPath: copy, overlayName: files.first.name));
  }

  Future<ui.Size?> _pngSize(File file) async {
    try {
      final codec = await ui.instantiateImageCodec(await file.readAsBytes());
      final frame = await codec.getNextFrame();
      return ui.Size(frame.image.width.toDouble(), frame.image.height.toDouble());
    } on Object {
      return null;
    }
  }

  // -- Music --------------------------------------------------------------

  Future<void> _pickMusic() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['mp3', 'm4a', 'wav'],
    );
    final picked = files.firstOrNull;
    final path = picked?.path;
    if (path == null) return;
    final copy = await _services.store.importMusic(File(path));
    try {
      final duration = await _player.setFilePath(copy);
      _songSeconds = duration == null ? null : duration.inMilliseconds / 1000;
    } on Object {
      _songSeconds = null;
    }
    _update(_draft.copyWith(musicPath: copy, musicName: picked!.name));
  }

  Future<void> _togglePreview() async {
    if (_previewing) {
      await _stopPreview();
      return;
    }
    final path = _draft.musicPath;
    if (path == null) return;
    final start = parseMinutesSeconds(_start.text) ?? _draft.musicStartSeconds;
    try {
      await _player.setFilePath(path);
      await _player.setVolume(_draft.musicVolume);
      await _player.seek(Duration(milliseconds: (start * 1000).round()));
      unawaited(_player.play());
      setState(() => _previewing = true);
      _previewStop = Timer(
        Duration(milliseconds: (_plan.seconds * 1000).round()),
        _stopPreview,
      );
    } on Object catch (error) {
      setState(() => _error = 'The song could not be played: $error');
    }
  }

  Future<void> _stopPreview() async {
    _previewStop?.cancel();
    await _player.stop();
    if (mounted) setState(() => _previewing = false);
  }

  RenderPlan get _plan => buildRenderPlan(_draft);

  double? get _musicWarningGap {
    final song = _songSeconds;
    if (_draft.musicPath == null || song == null) return null;
    final available = song - _draft.musicStartSeconds;
    return available < _draft.finalSeconds ? available : null;
  }

  // -- Save ---------------------------------------------------------------

  Future<void> _save() async {
    final next = _draft.copyWith(eventName: _name.text.trim());
    if (!next.isValid) {
      setState(() => _error = next.problems.first);
      return;
    }
    await _services.store.saveCaptureSettings(next);
    if (!mounted) return;
    setState(() => _draft = next);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Capture settings saved')),
    );
    Navigator.of(context).pop(true);
  }

  void _resetEffects() {
    _update(_draft.resetEffects());
  }

  Future<void> _openPairing() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const PairingScreen()),
    );
    await _loadPairing();
  }

  Future<void> _disconnect() async {
    await _services.store.clearPairing();
    await _services.uploads.setPairing(null);
    await _loadPairing();
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final canSave = _draft.canSaveWithName(_name.text);
    final warningGap = _musicWarningGap;
    return Scaffold(
      backgroundColor: paper,
      appBar: AppBar(
        title: const Text('Capture settings'),
        backgroundColor: paper,
        surfaceTintColor: Colors.transparent,
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
          children: [
            SetupCard(title: 'Event', children: [
              TextField(
                controller: _name,
                enabled: _services.session.event == null,
                maxLength: maxEventNameLength,
                textCapitalization: TextCapitalization.sentences,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Event name',
                  helperText: _services.session.event == null
                      ? 'Used for the Photos album, the file name and the Fotoshare event'
                      : 'End the event to change its name',
                  border: const OutlineInputBorder(),
                ),
              ),
            ]),
            SetupCard(title: 'Recording', children: [
              _KeyValue('Recording length', '${formatMultiple(_draft.recordingSeconds)} s'),
              _KeyValue('Final video length', '${formatMultiple(double.parse(_draft.finalSeconds.toStringAsFixed(2)))} s'),
              _KeyValue('Lens', '${_camera.lensLabel}, zoom ${formatMultiple(_camera.zoom)}×'),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const CameraSettingsScreen()),
                    );
                    if (mounted) {
                      setState(() => _camera = _services.store.loadCameraSettings());
                    }
                  },
                  child: const Text('Change in Camera settings'),
                ),
              ),
            ]),
            SetupCard(title: 'Speed effects', children: [
              _Timeline(segments: _draft.segments, reverse: _draft.reverse),
              const SizedBox(height: 12),
              for (var i = 0; i < _draft.segments.length; i++)
                _SegmentEditor(
                  index: i,
                  segment: _draft.segments[i],
                  reverse: _draft.reverse,
                  canRemove: _draft.segments.length > minSegments,
                  canMoveUp: i > 0,
                  canMoveDown: i < _draft.segments.length - 1,
                  onChanged: (s) => _setSegment(i, s),
                  onRemove: () => _removeSegment(i),
                  onMove: (by) => _moveSegment(i, by),
                ),
              if (_draft.segments.length < maxSegments)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _addSegment,
                    icon: const Icon(Icons.add),
                    label: const Text('Add segment'),
                  ),
                ),
              const Divider(height: 24),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Reverse (rewind)'),
                subtitle: const Text('Play the recording back to its first frame, so the video loops'),
                value: _draft.reverse,
                onChanged: (v) => _update(_draft.copyWith(reverse: v)),
              ),
              _KeyValue('Final video', '${formatMultiple(double.parse(plan.seconds.toStringAsFixed(2)))} s at 30 fps'),
              _KeyValue('Captured at', '${plan.captureFps} fps'),
            ]),
            SetupCard(title: 'Overlay', children: [
              Container(
                height: 200,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: const Color(0xFF14201D),
                  borderRadius: BorderRadius.circular(14),
                ),
                clipBehavior: Clip.antiAlias,
                child: _draft.overlayPath == null
                    ? const Center(
                        child: Text('No overlay: the video has no frame',
                            style: TextStyle(color: Colors.white54)))
                    : Image.file(File(_draft.overlayPath!), fit: BoxFit.contain),
              ),
              if (_draft.overlayName != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_draft.overlayName!, style: const TextStyle(color: muted)),
                ),
              if (_overlayError != null) NoticeText(_overlayError!, error: true),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _pickOverlay,
                    child: Text(_draft.overlayPath == null ? 'Attach overlay' : 'Replace'),
                  ),
                ),
                if (_draft.overlayPath != null) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => _update(_draft.copyWith(clearOverlay: true)),
                      child: const Text('Remove'),
                    ),
                  ),
                ],
              ]),
            ]),
            SetupCard(title: 'Music', children: [
              Text(_draft.musicName ?? 'No song: the video is silent',
                  style: const TextStyle(color: ink, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _pickMusic,
                    child: Text(_draft.musicPath == null ? 'Attach MP3' : 'Replace'),
                  ),
                ),
                if (_draft.musicPath != null) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => _update(_draft.copyWith(clearMusic: true)),
                      child: const Text('Remove'),
                    ),
                  ),
                ],
              ]),
              if (_draft.musicPath != null) ...[
                const SizedBox(height: 12),
                Row(children: [
                  SizedBox(
                    width: 110,
                    child: TextField(
                      controller: _start,
                      keyboardType: TextInputType.datetime,
                      decoration: const InputDecoration(labelText: 'Start at (m:ss)', border: OutlineInputBorder()),
                      onChanged: (text) {
                        final seconds = parseMinutesSeconds(text);
                        if (seconds != null) _update(_draft.copyWith(musicStartSeconds: seconds));
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: _togglePreview,
                    icon: Icon(_previewing ? Icons.stop : Icons.play_arrow),
                    label: Text(_previewing ? 'Stop' : 'Preview'),
                  ),
                ]),
                if (warningGap != null)
                  NoticeText('Song ends before the video – choose an earlier start'),
                const SizedBox(height: 8),
                Row(children: [
                  const Text('Volume'),
                  Expanded(
                    child: Slider(
                      value: _draft.musicVolume,
                      min: 0,
                      max: 1,
                      divisions: 20,
                      label: '${(_draft.musicVolume * 100).round()}%',
                      activeColor: ink,
                      onChanged: (v) => _update(_draft.copyWith(musicVolume: v)),
                    ),
                  ),
                  Text('${(_draft.musicVolume * 100).round()}%'),
                ]),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Fade out over the last second'),
                  value: _draft.musicFadeOut,
                  onChanged: (v) => _update(_draft.copyWith(musicFadeOut: v)),
                ),
              ],
            ]),
            SetupCard(title: 'Motion start', children: [
              _SliderRow(
                label: 'Sensitivity',
                valueText: _sensitivityLabel(_draft.motionThreshold),
                value: _draft.motionThreshold,
                min: minMotionThreshold,
                max: maxMotionThreshold,
                onChanged: (v) => _update(_draft.copyWith(motionThreshold: v)),
              ),
              _SliderRow(
                label: 'Confirm time',
                valueText: '${_draft.motionConfirmSeconds.toStringAsFixed(1)} s',
                value: _draft.motionConfirmSeconds,
                min: minMotionConfirmSeconds,
                max: maxMotionConfirmSeconds,
                divisions: 9,
                onChanged: (v) => _update(_draft.copyWith(motionConfirmSeconds: v)),
              ),
              const Text(
                'Short knocks are shorter than the confirm time and do not start a recording.',
                style: TextStyle(color: muted, fontSize: 12),
              ),
            ]),
            SetupCard(title: 'Flash', children: [
              _SliderRow(
                label: 'Brightness',
                valueText: '${(_draft.flashBrightness * 100).round()}%',
                value: _draft.flashBrightness,
                min: minFlashBrightness,
                max: 1,
                divisions: 9,
                onChanged: (v) => _update(_draft.copyWith(flashBrightness: v)),
              ),
              const Text(
                'The flash lights every recording and blinks twice when the recording stops. '
                'The booth iPhone should be on power during long events.',
                style: TextStyle(color: muted, fontSize: 12),
              ),
            ]),
            SetupCard(title: 'Fotoshare server', children: [
              Text(
                _pairing == null
                    ? 'Not connected. Videos are saved to the iPhone only.'
                    : 'Connected to ${_pairing!.address}',
                style: const TextStyle(color: ink),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: FilledButton(
                    onPressed: _openPairing,
                    style: inkButton(),
                    child: Text(_pairing == null ? 'Connect to Fotoshare' : 'Reconnect'),
                  ),
                ),
                if (_pairing != null) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton(onPressed: _disconnect, child: const Text('Disconnect')),
                  ),
                ],
              ]),
            ]),
            if (_error != null) NoticeText(_error!, error: true),
            const SizedBox(height: 8),
            SizedBox(
              height: 56,
              child: FilledButton(
                onPressed: canSave ? _save : null,
                style: inkButton(),
                child: const Text('Save', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: TextButton(
                onPressed: _resetEffects,
                child: const Text('Reset to template default'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _sensitivityLabel(double threshold) {
    final range = maxMotionThreshold - minMotionThreshold;
    final position = (threshold - minMotionThreshold) / range;
    if (position < 1 / 3) return 'Low';
    if (position < 2 / 3) return 'Medium';
    return 'High';
  }
}

class _KeyValue extends StatelessWidget {
  const _KeyValue(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Expanded(child: Text(label, style: const TextStyle(color: muted))),
          Text(value, style: const TextStyle(color: ink, fontWeight: FontWeight.w600)),
        ]),
      );
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.divisions,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Expanded(child: Text(label)),
            Text(valueText, style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
          Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            activeColor: ink,
            onChanged: onChanged,
          ),
        ],
      );
}

/// A coloured bar showing the forward pass and the rewind (CAP-8).
class _Timeline extends StatelessWidget {
  const _Timeline({required this.segments, required this.reverse});

  final List<Segment> segments;
  final bool reverse;

  static Color _colorFor(double speed) {
    if (speed < 1) return const Color(0xFF3E6B5C);
    if (speed == 1) return const Color(0xFFB9C7BF);
    return const Color(0xFFD6F28B);
  }

  @override
  Widget build(BuildContext context) {
    final parts = <Widget>[];
    for (final s in segments) {
      parts.add(Expanded(
        flex: (s.forwardSeconds * 100).round().clamp(1, 100000),
        child: Container(height: 14, color: _colorFor(s.speed)),
      ));
    }
    if (reverse) {
      parts.add(const SizedBox(width: 4));
      for (final s in segments.reversed) {
        parts.add(Expanded(
          flex: (s.rewindSeconds * 100).round().clamp(1, 100000),
          child: Container(height: 14, color: _colorFor(s.rewindSpeed).withValues(alpha: .55)),
        ));
      }
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Row(children: parts),
    );
  }
}

class _SegmentEditor extends StatelessWidget {
  const _SegmentEditor({
    required this.index,
    required this.segment,
    required this.reverse,
    required this.canRemove,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onChanged,
    required this.onRemove,
    required this.onMove,
  });

  final int index;
  final Segment segment;
  final bool reverse;
  final bool canRemove;
  final bool canMoveUp;
  final bool canMoveDown;
  final ValueChanged<Segment> onChanged;
  final VoidCallback onRemove;
  final ValueChanged<int> onMove;

  @override
  Widget build(BuildContext context) {
    final forward = formatMultiple(double.parse(segment.forwardSeconds.toStringAsFixed(2)));
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: paper,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text('Segment ${index + 1}', style: const TextStyle(fontWeight: FontWeight.w800, color: ink)),
            const Spacer(),
            IconButton(
              tooltip: 'Move up',
              onPressed: canMoveUp ? () => onMove(-1) : null,
              icon: const Icon(Icons.arrow_upward),
            ),
            IconButton(
              tooltip: 'Move down',
              onPressed: canMoveDown ? () => onMove(1) : null,
              icon: const Icon(Icons.arrow_downward),
            ),
            IconButton(
              tooltip: 'Remove',
              onPressed: canRemove ? onRemove : null,
              icon: const Icon(Icons.delete_outline),
            ),
          ]),
          Row(children: [
            Expanded(
              child: Slider(
                value: segment.seconds,
                min: minSegmentSeconds,
                max: maxSegmentSeconds,
                divisions: 95,
                label: '${segment.seconds.toStringAsFixed(1)} s',
                activeColor: ink,
                onChanged: (v) => onChanged(segment.copyWith(seconds: double.parse(v.toStringAsFixed(1)))),
              ),
            ),
            SizedBox(width: 58, child: Text('${segment.seconds.toStringAsFixed(1)} s', textAlign: TextAlign.right)),
          ]),
          Row(children: [
            Expanded(
              child: _SpeedPicker(
                label: 'Speed',
                value: segment.speed,
                onChanged: (v) => onChanged(segment.copyWith(speed: v)),
              ),
            ),
            if (reverse) ...[
              const SizedBox(width: 10),
              Expanded(
                child: _SpeedPicker(
                  label: 'Rewind speed',
                  value: segment.rewindSpeed,
                  onChanged: (v) => onChanged(segment.copyWith(rewindSpeed: v)),
                ),
              ),
            ],
          ]),
          const SizedBox(height: 6),
          Text(
            '${segment.seconds.toStringAsFixed(1)} s at ${formatMultiple(segment.speed)}× → $forward s',
            style: const TextStyle(color: muted, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _SpeedPicker extends StatelessWidget {
  const _SpeedPicker({required this.label, required this.value, required this.onChanged});

  final String label;
  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => DropdownButtonFormField<double>(
        // Keyed on the value so a reset or a restored setting shows at once.
        key: ValueKey('$label-$value'),
        initialValue: speedChoices.contains(value) ? value : 1.0,
        isDense: true,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
        items: [
          for (final s in speedChoices)
            DropdownMenuItem(value: s, child: Text(speedLabel(s), style: const TextStyle(fontSize: 13))),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );
}
