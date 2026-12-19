// The current Flutter UI remains on Material for Android compatibility.
// Keep this explicit until the project intentionally migrates to material_ui.
// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import 'api_client.dart';
import 'ble_protocol.dart';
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
  String adapter = 'checking';
  String hardware = 'checking';
  String backend = 'not tested';
  String verificationMode = 'unknown';
  Map<Permission, PermissionStatus> permissions = const {};
  bool refreshing = false;
  bool testAdvertising = false;
  bool testScanning = false;
  String testMessage = 'No standalone BLE test run yet.';

  @override
  void initState() {
    super.initState();
    unawaited(refresh());
  }

  Future<void> refresh() async {
    if (refreshing) return;
    setState(() => refreshing = true);
    try {
      try {
        adapter = FlutterBluePlus.adapterStateNow.name;
        if (adapter == BluetoothAdapterState.unknown.name) {
          adapter =
              (await FlutterBluePlus.adapterState
                      .where((state) => state != BluetoothAdapterState.unknown)
                      .first
                      .timeout(const Duration(seconds: 5)))
                  .name;
        }
      } catch (error) {
        adapter = 'error: $error';
        widget.ble.log.add('diagnostics adapter error: $error');
      }
      try {
        hardware = (await FlutterBluePlus.isSupported).toString();
      } catch (error) {
        hardware = 'error: $error';
        widget.ble.log.add('diagnostics hardware error: $error');
      }
      try {
        permissions = await widget.ble.permissionStatus();
      } catch (error) {
        widget.ble.log.add('diagnostics permission error: $error');
      }
      if (widget.api != null) {
        try {
          backend = await widget.api!.health() ? 'reachable' : 'unhealthy';
          verificationMode = await widget.api!.verificationMode();
        } catch (error) {
          backend = 'unreachable';
          widget.ble.log.add('backend health failed: $error');
        }
      }
    } finally {
      if (mounted) setState(() => refreshing = false);
    }
  }

  Future<void> testAdvertise() async {
    if (testAdvertising || testScanning || widget.ble.isScanning) return;
    setState(() {
      testAdvertising = true;
      testMessage = 'Starting ${BleProtocol.testAdvertisingName}...';
    });
    try {
      await widget.ble.advertise(
        BleProtocol.testServiceUuid,
        sessionId: 'TEST',
      );
      testMessage =
          'Advertising ${BleProtocol.testAdvertisingName} on ${BleProtocol.testServiceUuid}.';
    } catch (error) {
      testMessage = 'Advertising failed: $error';
    } finally {
      if (mounted) {
        setState(() => testAdvertising = false);
        await refresh();
      }
    }
  }

  Future<void> stopAdvertising() async {
    try {
      await widget.ble.stopAdvertising();
      testMessage = 'Standalone advertising stopped.';
    } catch (error) {
      testMessage = 'Stopping advertising failed: $error';
    }
    if (mounted) {
      setState(() {});
      await refresh();
    }
  }

  Future<void> testScan() async {
    if (testScanning || testAdvertising || widget.ble.isScanning) return;
    setState(() {
      testScanning = true;
      testMessage = 'Scanning for ${BleProtocol.testAdvertisingName}...';
    });
    try {
      await widget.ble.scan(
        BleProtocol.testServiceUuid,
        expectedName: BleProtocol.testAdvertisingName,
      );
      testMessage =
          'Test beacon detected: ${widget.ble.lastMatchedServiceUuid} '
          'RSSI ${widget.ble.lastMatchedRssi ?? 'unknown'} '
          '(${widget.ble.lastMatchedDeviceId ?? 'redacted'}).';
    } catch (error) {
      testMessage = 'Scanning failed or timed out: $error';
    } finally {
      if (mounted) {
        setState(() => testScanning = false);
        await refresh();
      }
    }
  }

  Future<void> stopScanning() async {
    try {
      await widget.ble.stopScanning();
      testMessage = 'Scan stop requested.';
    } catch (error) {
      testMessage = 'Stopping scan failed: $error';
    }
    if (mounted) {
      setState(() {});
      await refresh();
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
          Text('Bluetooth adapter: $adapter'),
          Text('BLE hardware supported: $hardware'),
          Text(
            'Advertising: ${widget.ble.isAdvertising ? 'active' : 'inactive'}',
          ),
          Text('Scanning: ${widget.ble.isScanning ? 'active' : 'inactive'}'),
          Text('Backend: $backend'),
          Text('Secure GATT mode: $verificationMode'),
          Text('Faculty GATT registration: ${widget.ble.secureGattRegistrationStatus}'),
          Text('Secure GATT readiness: ${widget.ble.secureGattStatus}'),
          Text('Expected service: ${BleProtocol.normalizeUuid(widget.ble.lastMatchedServiceUuid ?? 'session UUID from QR')}'),
          Text('Expected challenge characteristic: ${BleProtocol.normalizeUuid(BleService.gattChallengeCharacteristicUuid)}'),
          Text('Expected response characteristic: ${BleProtocol.normalizeUuid(BleService.gattResponseCharacteristicUuid)}'),
          Text('Discovered services: ${widget.ble.lastDiscoveredServices.join(', ')}'),
          Text('Discovered characteristics: ${widget.ble.lastDiscoveredCharacteristics.join(', ')}'),
          Text('GATT MTU: ${widget.ble.lastGattMtu ?? 'not connected'}; frame max: ${GattFrames.maxFrameBytes} bytes'),
          const SizedBox(height: 8),
          const Text(
            'Permissions',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          for (final entry in permissions.entries)
            Text('${entry.key}: ${entry.value.name}'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(
                onPressed: refreshing ? null : refresh,
                child: Text(refreshing ? 'Refreshing...' : 'Refresh status'),
              ),
              OutlinedButton(
                onPressed: testAdvertising || testScanning
                    ? null
                    : testAdvertise,
                child: const Text('Test advertising'),
              ),
              OutlinedButton(
                onPressed: widget.ble.isAdvertising && !testAdvertising
                    ? stopAdvertising
                    : null,
                child: const Text('Stop advertising'),
              ),
              OutlinedButton(
                onPressed: testScanning || testAdvertising ? null : testScan,
                child: Text(testScanning ? 'Scanning...' : 'Test scanning'),
              ),
              OutlinedButton(
                onPressed: widget.ble.isScanning ? stopScanning : null,
                child: const Text('Stop scanning'),
              ),
              OutlinedButton(
                onPressed: () => widget.ble.log.clear(),
                child: const Text('Clear logs'),
              ),
              OutlinedButton(
                onPressed: () => Clipboard.setData(
                  ClipboardData(text: widget.ble.log.export()),
                ),
                child: const Text('Copy logs'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(testMessage),
            ),
          ),
          const Text(
            'Standalone test identifiers',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          Text('Service UUID: ${BleProtocol.testServiceUuid}'),
          Text('Advertising name: ${BleProtocol.testAdvertisingName}'),
          const SizedBox(height: 12),
          const Text(
            'Recent redacted diagnostics',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          for (final entry in snapshot.data ?? const <DiagnosticEntry>[])
            Text(entry.toString()),
          const SizedBox(height: 12),
          const Text(
            'Standalone mode never calls attendance APIs or requires the backend.',
          ),
        ],
      ),
    ),
  );
}
