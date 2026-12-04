import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:moetalk/media_download.dart';

class _SavePicker extends FilePicker {
  _SavePicker(this.directory);

  final Directory directory;
  String? fileName;
  bool cancel = false;

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    this.fileName = fileName;
    return cancel ? null : '${directory.path}/$fileName';
  }
}

void main() {
  test('saves inline audio, a local image and remote media as original bytes',
      () async {
    final directory = await Directory.systemTemp.createTemp('moetalk-media');
    addTearDown(() => directory.delete(recursive: true));
    final picker = _SavePicker(directory);
    FilePicker.platform = picker;

    final image = File('${directory.path}/image with spaces.webp');
    await image.writeAsBytes([4, 5, 6]);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response.headers.contentType = ContentType('audio', 'mpeg');
      request.response.add([7, 8, 9]);
      request.response.close();
    });

    for (final (reference, isImage, extension, bytes) in [
      ('data:audio/wav;base64,AQID', false, 'wav', [1, 2, 3]),
      (image.path, true, 'webp', [4, 5, 6]),
      (
        'http://127.0.0.1:${server.port}/media?token=test',
        false,
        'mp3',
        [7, 8, 9]
      ),
    ]) {
      expect(
        await saveMediaReference(reference,
            fileName: 'result', dialogTitle: 'Save', isImage: isImage),
        isTrue,
      );
      expect(picker.fileName, 'result.$extension');
      expect(await File('${directory.path}/result.$extension').readAsBytes(),
          bytes);
    }

    picker.cancel = true;
    expect(
      await saveMediaReference('data:audio/wav;base64,AQID',
          fileName: 'cancelled', dialogTitle: 'Save', isImage: false),
      isFalse,
    );
    expect(await File('${directory.path}/cancelled.wav').exists(), isFalse);
  });
}
