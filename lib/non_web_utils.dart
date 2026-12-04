import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import 'utils.dart';

Future<void> requestNotificationPermission() async {
  var permission = await Permission.notification.status;
  if (!permission.isGranted) {
    await Permission.notification.request();
  }
}

Future<bool> writeFile(String data) async {
  if (Platform.isAndroid) {
    return await writeFileAndroid(data);
  } else if (Platform.isWindows) {
    return await writeFileWindows(data);
  } else {
    debugPrint('Unsupported platform');
    return false;
  }
}

Future<bool> writePngFile(Uint8List outputBytes) async {
  return _saveBytes(
    outputBytes,
    dialogTitle: '请保存角色卡',
    fileName:
        'MoeAvatar_${getTimeStr(DateTime.now().millisecondsSinceEpoch)}.png',
  );
}

Future<bool> _saveBytes(
  Uint8List bytes, {
  required String dialogTitle,
  required String fileName,
}) async {
  try {
    return await saveFileBytes(bytes,
        dialogTitle: dialogTitle, fileName: fileName);
  } catch (e) {
    debugPrint('Error saving file: $e');
    return false;
  }
}

/// Returns false when the user dismisses the save dialog.
Future<bool> saveFileBytes(
  Uint8List bytes, {
  required String dialogTitle,
  required String fileName,
  String mimeType = 'application/octet-stream',
}) async {
  final isMobile = Platform.isAndroid || Platform.isIOS;
  final outputFile = await FilePicker.platform.saveFile(
    dialogTitle: dialogTitle,
    fileName: fileName,
    type: FileType.custom,
    allowedExtensions: [fileName.split('.').last],
    bytes: isMobile ? bytes : null,
  );
  if (outputFile == null) return false;

  // The mobile picker writes the bytes through the system document URI.
  if (!isMobile) await File(outputFile).writeAsBytes(bytes);
  return true;
}

Future<bool> writeFileAndroid(String data) async {
  final timeStamp = getTimeStr(DateTime.now().millisecondsSinceEpoch);
  return _saveBytes(
    Uint8List.fromList(utf8.encode(data)),
    dialogTitle: '请保存备份文件',
    fileName: 'MoeBackup_$timeStamp.json',
  );
}

Future<bool> writeFileWindows(String data) async {
  try {
    Directory? directory = await getDownloadsDirectory();
    String path = directory?.path ?? '';
    String timeStamp = getTimeStr(DateTime.now().millisecondsSinceEpoch);
    File file = File('$path/MoeBackup_$timeStamp.json');
    await file.writeAsString(data);
    debugPrint('write file: ${file.path}');
    return true;
  } catch (e) {
    debugPrint('Error writing file: $e');
    return false;
  }
}
