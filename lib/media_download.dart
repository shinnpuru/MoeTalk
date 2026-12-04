import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'media_store_io.dart' if (dart.library.html) 'media_store_web.dart';
import 'non_web_utils.dart' if (dart.library.html) 'web_utils.dart';

Future<bool> saveMediaReference(
  String reference, {
  required String fileName,
  required String dialogTitle,
  required bool isImage,
}) async {
  final uri = Uri.tryParse(reference);
  final Uint8List bytes;
  String? mimeType;
  if (uri?.data case final data?) {
    bytes = data.contentAsBytes();
    mimeType = data.mimeType;
  } else if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
    final response = await http.get(uri).timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw StateError('Media download failed (HTTP ${response.statusCode})');
    }
    bytes = response.bodyBytes;
    mimeType = response.headers['content-type']?.split(';').first;
  } else {
    bytes = await readLocalMediaBytes(reference);
  }
  if (bytes.isEmpty) throw const FormatException('Empty media file');

  final extension = _fileExtension(uri?.path ?? reference, mimeType, isImage);
  return saveFileBytes(
    bytes,
    dialogTitle: dialogTitle,
    fileName: '$fileName.$extension',
    mimeType: mimeType ?? 'application/octet-stream',
  );
}

String _fileExtension(String path, String? mimeType, bool isImage) {
  final type = mimeType?.trim().toLowerCase() ?? '';
  final prefix = isImage ? 'image/' : 'audio/';
  if (type.startsWith(prefix)) {
    final subtype = type.substring(prefix.length);
    switch (subtype) {
      case 'jpeg':
        return 'jpg';
      case 'mpeg':
        return 'mp3';
      case 'wave':
      case 'x-wav':
        return 'wav';
      case 'mp4':
      case 'x-m4a':
        return 'm4a';
      case 'x-flac':
        return 'flac';
      default:
        if (RegExp(r'^[a-z0-9]{2,5}$').hasMatch(subtype)) return subtype;
    }
  }
  return RegExp(r'\.([a-z0-9]{2,5})$')
          .firstMatch(path.toLowerCase())
          ?.group(1) ??
      (isImage ? 'png' : 'wav');
}
