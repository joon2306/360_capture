import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/app_services.dart';
import '../services/fotoshare_api.dart';
import '../ui/style.dart';
import '../util.dart';

/// Connects the booth to the Fotoshare server by scanning the pairing QR code
/// (CAP-24 to CAP-28). Pops with `true` when a new pairing was saved.
class PairingScreen extends StatefulWidget {
  const PairingScreen({super.key});

  @override
  State<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends State<PairingScreen> {
  final _services = AppServices.instance;
  final _deviceName = TextEditingController(text: 'Booth Camera iPhone');
  final _scanner = MobileScannerController(detectionSpeed: DetectionSpeed.noDuplicates);

  Pairing? _pairing;
  bool _busy = false;
  String? _message;
  bool _messageIsError = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final pairing = await _services.store.loadPairing();
    if (mounted) setState(() => _pairing = pairing);
  }

  @override
  void dispose() {
    _deviceName.dispose();
    _scanner.dispose();
    super.dispose();
  }

  void _show(String text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _message = text;
      _messageIsError = error;
    });
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_busy) return;
    final raw = capture.barcodes.firstOrNull?.rawValue;
    if (raw == null) return;
    final Map<String, dynamic> qr;
    try {
      qr = jsonDecode(raw) as Map<String, dynamic>;
      if (qr['address'] is! String || qr['pairingToken'] is! String) {
        throw const FormatException('missing fields');
      }
    } on Object {
      _show('That code is not a Fotoshare pairing code.', error: true);
      return;
    }
    final name = _deviceName.text.trim();
    if (name.isEmpty) {
      _show('Enter a device name first.', error: true);
      return;
    }
    setState(() {
      _busy = true;
      _message = 'Pairing…';
      _messageIsError = false;
    });
    try {
      final pairing = await _services.api.pair(qr: qr, deviceName: name);
      await _services.store.savePairing(pairing);
      await _services.uploads.setPairing(pairing);
      await _scanner.stop();
      if (mounted) Navigator.of(context).pop(true);
    } on Object catch (error) {
      _show('Pairing failed: $error', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _test() async {
    final pairing = _pairing;
    if (pairing == null) return;
    _show('Checking…');
    try {
      final health = await _services.api.health(pairing.address);
      final gb = health.freeBytes / (1024 * 1024 * 1024);
      _show('Connected: server ${health.version}, ${gb.toStringAsFixed(1)} GB free'
          '${health.albumWritable ? '' : ' · album folder not writable'}');
    } on Object catch (error) {
      _show('Not reachable: $error', error: true);
    }
  }

  Future<void> _disconnect() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Disconnect from Fotoshare?'),
        content: const Text('Videos will be saved to the iPhone only until you connect again.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Disconnect')),
        ],
      ),
    );
    if (ok != true) return;
    await _services.store.clearPairing();
    await _services.uploads.setPairing(null);
    if (mounted) Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    final pairing = _pairing;
    return Scaffold(
      backgroundColor: paper,
      appBar: AppBar(
        title: const Text('Fotoshare server'),
        backgroundColor: paper,
        surfaceTintColor: Colors.transparent,
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: pairing != null
              ? _connected(pairing)
              : _scanning(),
        ),
      ),
    );
  }

  Widget _connected(Pairing pairing) => ListView(
        children: [
          SetupCard(title: 'Connected', children: [
            Text(pairing.address, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: ink)),
            const SizedBox(height: 6),
            const Text('Videos are sent to the server while the event runs.', style: TextStyle(color: muted)),
          ]),
          SizedBox(
            height: 54,
            child: OutlinedButton(onPressed: _test, child: const Text('Test connection')),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 54,
            child: OutlinedButton(
              onPressed: () => setState(() {
                _pairing = null;
                _message = null;
              }),
              child: const Text('Scan pairing code'),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 54,
            child: OutlinedButton(
              onPressed: _disconnect,
              style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFB3412F)),
              child: const Text('Disconnect'),
            ),
          ),
          if (_message != null) NoticeText(_message!, error: _messageIsError),
        ],
      );

  Widget _scanning() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'On the booth PC, open http://127.0.0.1:8080/pair and scan the code shown there.',
            style: TextStyle(color: muted),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _deviceName,
            maxLength: 128,
            decoration: const InputDecoration(labelText: 'Device name', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: MobileScanner(controller: _scanner, onDetect: _onDetect),
            ),
          ),
          if (_message != null) NoticeText(_message!, error: _messageIsError),
        ],
      );
}
