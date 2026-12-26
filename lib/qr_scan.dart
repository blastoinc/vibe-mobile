import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'l10n/app_localizations.dart';

bool get canUseCamera =>
    !kIsWeb && (Platform.isIOS || Platform.isAndroid);

/// Camera scanner with a paste fallback for tests and emulators.
Future<String?> scanQrLogin(BuildContext context) {
  return Navigator.of(context).push<String>(
    MaterialPageRoute(builder: (_) => const QrScanPage()),
  );
}

class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});
  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  final paste = TextEditingController();
  bool handled = false;

  @override
  void dispose() {
    paste.dispose();
    super.dispose();
  }

  void finish(String value) {
    if (handled || value.trim().isEmpty) return;
    handled = true;
    Navigator.pop(context, value.trim());
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    return Scaffold(
      appBar: AppBar(title: Text(strings.scanQr)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            if (canUseCamera)
              SizedBox(
                height: 280,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: MobileScanner(
                    onDetect: (capture) {
                      final value = capture.barcodes
                          .map((code) => code.rawValue)
                          .whereType<String>()
                          .firstWhere((text) => text.isNotEmpty, orElse: () => '');
                      if (value.isNotEmpty) finish(value);
                    },
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Text(strings.pasteQr),
            const SizedBox(height: 8),
            TextField(
              controller: paste,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(labelText: strings.pasteQr),
              onSubmitted: finish,
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => finish(paste.text),
              child: Text(strings.continueAction),
            ),
          ],
        ),
      ),
    );
  }
}
