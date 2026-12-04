// notification_permission_web.dart
import 'dart:async';
import 'dart:html' as html;
import 'utils.dart';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show debugPrint;

Future<void> requestNotificationPermission() async {
  final permission = await html.window.navigator.permissions?.query({'name': 'notifications'});
  if (permission?.state != 'granted') {
    final result = await html.Notification.requestPermission();
    if (result != 'granted') {
      // Handle the case where the user denies the permission
      print('Notification permission denied');
    }
  }
}

Future<bool> writeFile(String data) async {
  try {
    final blob = html.Blob([data], 'text/plain', 'native');
    final url = html.Url.createObjectUrlFromBlob(blob);
    final anchor = html.AnchorElement(href: url)
      ..setAttribute('download', 'MoeBackup_${getTimeStr(DateTime.now().millisecondsSinceEpoch)}.json')
      ..click();
    html.Url.revokeObjectUrl(url);
    return true;
  } catch (e) {
    debugPrint('Error writing file: $e');
    return false;
  }
}

Future<bool> writePngFile(Uint8List data) async {
  try {
    return await saveFileBytes(
      data,
      dialogTitle: '请保存角色卡',
      fileName:
          'MoeAvatar_${getTimeStr(DateTime.now().millisecondsSinceEpoch)}.png',
      mimeType: 'image/png',
    );
  } catch (e) {
    debugPrint('Error writing PNG file: $e');
    return false;
  }
}

Future<bool> saveFileBytes(
  Uint8List bytes, {
  required String dialogTitle,
  required String fileName,
  String mimeType = 'application/octet-stream',
}) async {
  final url = html.Url.createObjectUrlFromBlob(html.Blob([bytes], mimeType));
  final anchor = html.AnchorElement(href: url)..download = fileName;
  html.document.body?.append(anchor);
  try {
    anchor.click();
    return true;
  } finally {
    anchor.remove();
    unawaited(Future<void>.delayed(
      const Duration(seconds: 1),
      () => html.Url.revokeObjectUrl(url),
    ));
  }
}
