import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../models/physical_device_model.dart';

/// Renders and exports printable PNG device labels containing the scannable QR
/// code and human-readable device metadata (never plaintext claim tokens).
class QrLabelExporter {
  Future<Uint8List> renderLabelPngBytes({
    required PhysicalDevice device,
    required String claimQrUri,
  }) async {
    const double width = 600;
    const double height = 760;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, const Rect.fromLTWH(0, 0, width, height));

    // Clean white label background with subtle border.
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, width, height),
      Paint()..color = Colors.white,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(16, 16, width - 32, height - 32),
        const Radius.circular(20),
      ),
      Paint()
        ..color = const Color(0xFF1D9E75)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );

    _drawCenteredText(
      canvas: canvas,
      text: 'ScaleVision Device Label',
      y: 44,
      maxWidth: width - 64,
      style: const TextStyle(
        color: Color(0xFF0F6E56),
        fontSize: 28,
        fontWeight: FontWeight.w700,
      ),
    );

    // QR code with generous quiet zone.
    const double qrSize = 400;
    const double qrLeft = (width - qrSize) / 2;
    const double qrTop = 104;
    final painter = QrPainter(
      data: claimQrUri,
      version: QrVersions.auto,
      gapless: true,
      eyeStyle: const QrEyeStyle(
        eyeShape: QrEyeShape.square,
        color: Colors.black,
      ),
      dataModuleStyle: const QrDataModuleStyle(
        dataModuleShape: QrDataModuleShape.square,
        color: Colors.black,
      ),
    );

    canvas.save();
    canvas.translate(qrLeft, qrTop);
    painter.paint(canvas, const Size(qrSize, qrSize));
    canvas.restore();

    _drawCenteredText(
      canvas: canvas,
      text: 'Device ID: ${device.deviceId}',
      y: 536,
      maxWidth: width - 64,
      style: const TextStyle(
        color: Colors.black87,
        fontSize: 24,
        fontWeight: FontWeight.w700,
      ),
    );

    final modelText = device.hardwareModel.trim().isNotEmpty
        ? device.hardwareModel.trim()
        : 'ScaleVision Hardware';
    _drawCenteredText(
      canvas: canvas,
      text: 'Model: $modelText',
      y: 578,
      maxWidth: width - 64,
      style: const TextStyle(
        color: Colors.black87,
        fontSize: 20,
        fontWeight: FontWeight.w500,
      ),
    );

    _drawCenteredText(
      canvas: canvas,
      text:
          '${device.deviceType.displayLabel} · ${device.gangCount} Gang${device.gangCount == 1 ? '' : 's'}',
      y: 614,
      maxWidth: width - 64,
      style: const TextStyle(color: Colors.black54, fontSize: 18),
    );

    if (device.serialNumber.trim().isNotEmpty) {
      _drawCenteredText(
        canvas: canvas,
        text: 'S/N: ${device.serialNumber.trim()}',
        y: 648,
        maxWidth: width - 64,
        style: const TextStyle(color: Colors.black54, fontSize: 16),
      );
    }

    _drawCenteredText(
      canvas: canvas,
      text: 'Scan in ScaleVision App to Register',
      y: 690,
      maxWidth: width - 64,
      style: const TextStyle(
        color: Color(0xFF1D9E75),
        fontSize: 16,
        fontWeight: FontWeight.w600,
      ),
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(width.toInt(), height.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    if (byteData == null) {
      throw StateError('Failed to encode QR label image as PNG.');
    }
    return byteData.buffer.asUint8List();
  }

  Future<File> exportAndShareLabel({
    required PhysicalDevice device,
    required String claimQrUri,
    Directory? outputDirOverride,
    bool share = true,
  }) async {
    final pngBytes = await renderLabelPngBytes(
      device: device,
      claimQrUri: claimQrUri,
    );
    final dir = outputDirOverride ?? await getTemporaryDirectory();
    final safeId = device.deviceId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final file = File('${dir.path}/scalevision_label_$safeId.png');
    await file.writeAsBytes(pngBytes, flush: true);

    if (share) {
      await SharePlus.instance.share(
        ShareParams(
          files: <XFile>[XFile(file.path)],
          text:
              'ScaleVision QR Label (${device.deviceId} · ${device.hardwareModel})',
        ),
      );
    }
    return file;
  }

  void _drawCenteredText({
    required Canvas canvas,
    required String text,
    required double y,
    required double maxWidth,
    required TextStyle style,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '...',
    )..layout(maxWidth: maxWidth);

    final dx = ((maxWidth - painter.width) / 2) + 32;
    painter.paint(canvas, Offset(dx, y));
  }
}
