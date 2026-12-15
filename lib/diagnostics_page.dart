// The current Flutter UI remains on Material for Android compatibility.
// Keep this explicit until the project intentionally migrates to material_ui.
// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'api_client.dart';
import 'ble_service.dart';
import 'diagnostics.dart';

class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({required this.ble, required this.api, super.key});
  final BleService ble;
  final ApiClient? api;

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  String adapter = 'unknown';
  String hardware = 'unknown';
  String backend = 'not tested';
  bool testScanning = false;

  Future<void> refresh() async {
    try {
      adapter = (await FlutterBluePlus.adapterState.first).name;
      hardware = (await FlutterBluePlus.isSupported) ? 'supported' : 'unsupported';
    } catch (error) {
      widget.ble.log.add('diagnostics adapter error: $error');
    }
    if (widget.api != null) {
      try {
        backend = await widget.api!.health() ? 'reachable' : 'unhealthy';
      } catch (error) {
        backend = 'unreachable';
        widget.ble.log.add('backend health failed: $error');
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> testAdvertise() async {
    try {
      await widget.ble.advertise(BleService.characteristicUuid, sessionId: 'test-mode');
    } catch (error) {
      widget.ble.log.add('test advertising failed: $error');
    }
    if (mounted) setState(() {});
  }

  Future<void> testScan() async {
    if (testScanning) return;
    setState(() => testScanning = true);
    try {
      await widget.ble.scan(BleService.characteristicUuid, expectedName: 'SA-testmode');
    } catch (error) {
      widget.ble.log.add('test scanning failed: $error');
    } finally {
      if (mounted) setState(() => testScanning = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('BLE diagnostics')),
    body: StreamBuilder<List<DiagnosticEntry>>(
      stream: widget.ble.log.changes,
      initialData: widget.ble.log.entries,
      builder: (context, snapshot) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Runtime: ${Theme.of(context).platform} / ${DateTime.now().timeZoneName}'),
          Text('Dart: ${const String.fromEnvironment('dart.version', defaultValue: 'runtime')}'),
          Text('Bluetooth adapter: $adapter'),
          Text('BLE hardware: $hardware'),
          Text('Advertising: ${widget.ble.isAdvertising ? 'active' : 'inactive'}'),
          Text('Scanning: ${widget.ble.isScanning ? 'active' : 'inactive'}'),
          Text('Backend: $backend'),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton(onPressed: refresh, child: const Text('Refresh status')),
            OutlinedButton(onPressed: testAdvertise, child: const Text('Test advertising')),
            OutlinedButton(onPressed: widget.ble.stopAdvertising, child: const Text('Stop advertising')),
            OutlinedButton(onPressed: testScanning ? null : testScan, child: Text(testScanning ? 'Scanning...' : 'Test scanning')),
            OutlinedButton(onPressed: () => widget.ble.log.clear(), child: const Text('Clear logs')),
            OutlinedButton(
              onPressed: () => Clipboard.setData(ClipboardData(text: widget.ble.log.export())),
              child: const Text('Copy logs'),
            ),
          ]),
          const SizedBox(height: 12),
          const Text('Recent redacted diagnostics', style: TextStyle(fontWeight: FontWeight.bold)),
          for (final entry in snapshot.data ?? const <DiagnosticEntry>[]) Text(entry.toString()),
          const SizedBox(height: 12),
          const Text('Standalone mode uses the test UUID/name only and never calls attendance APIs.'),
        ],
      ),
    ),
  );
}
