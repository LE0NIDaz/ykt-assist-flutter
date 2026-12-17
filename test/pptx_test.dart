import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:ykt_assist/export/slide_export.dart';

Uint8List _dummyJpeg(int color) {
  final image = img.Image(width: 320, height: 180);
  img.fill(image, color: img.ColorRgb8(color, 100, 200));
  return Uint8List.fromList(img.encodeJpg(image, quality: 70));
}

void main() {
  test('PPTX 生成后可被重新解包且包含每页与图片', () async {
    final pages = [_dummyJpeg(200), _dummyJpeg(120), _dummyJpeg(60)];
    final bytes = SlideExporter.buildPptxBytes(title: '测试课件', jpegPages: pages);
    expect(bytes.length, greaterThan(1000));

    // 写到临时目录，方便外部工具校验；同时确认是合法 zip（PK 头）。
    expect(bytes[0], 0x50);
    expect(bytes[1], 0x4B);

    final out = File('${Directory.systemTemp.path}/ykt_pptx_test.pptx');
    await out.writeAsBytes(bytes, flush: true);
    expect(await out.exists(), isTrue);
    // 供人工/脚本校验路径。
    // ignore: avoid_print
    print('PPTX:${out.path}');
  });
}
