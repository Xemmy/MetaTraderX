import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../core/settings/connection_string.dart';

/// Scans the bridge's pairing QR and pops with the `mtx1:` string. Only a
/// valid pairing code ends the scan; anything else in view is ignored.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key});

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  bool _done = false;

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    final pairing = pairingFromBarcodes([for (final b in capture.barcodes) b.rawValue]);
    if (pairing == null) return;
    _done = true;
    Navigator.of(context).pop(pairing);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Scan pairing code')),
      body: Stack(
        children: [
          MobileScanner(
            onDetect: _onDetect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'The camera is not available. Allow camera access in the phone settings, '
                  'or paste the connection string instead.',
                  style: Theme.of(context).textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              width: double.infinity,
              color: scheme.inverseSurface,
              padding: const EdgeInsets.all(16),
              child: Text(
                'Point the camera at the QR code from the bridge.',
                style: TextStyle(color: scheme.onInverseSurface),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
