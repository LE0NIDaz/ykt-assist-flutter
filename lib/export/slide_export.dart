import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path_provider/path_provider.dart';

import '../core/errors.dart';
import '../core/media_store.dart';
import '../core/storage_prefs.dart';
import '../models/presentation.dart';

/// 课件导出：单页图片、图片版 PPTX、图片 ZIP。
class SlideExporter {
  SlideExporter._();

  /// 保存单页图片：默认进系统相册（Android 的 Pictures/雨课堂助手），返回路径。
  static Future<String> saveSlideImage(
    Uint8List bytes,
    String presentationTitle,
    int pageNumber,
  ) async {
    final name = '${_safeName(presentationTitle)}_第${pageNumber}页.jpg';
    return _saveBytes(bytes, name, mime: 'image/jpeg', image: true);
  }

  /// 图片 ZIP。
  static Future<String> exportZip(
    Presentation presentation,
    Future<Uint8List?> Function(String url) downloader, {
    void Function(int done, int total)? onProgress,
  }) async {
    if (presentation.slides.isEmpty) throw RainException('课件没有页面');
    final archive = Archive();
    var done = 0;
    for (var i = 0; i < presentation.slides.length; i++) {
      final slide = presentation.slides[i];
      final url = slide.bestImage;
      if (url == null) continue;
      final bytes = await downloader(url);
      if (bytes == null) continue;
      final name = 'page_${(i + 1).toString().padLeft(3, '0')}.jpg';
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
      done++;
      onProgress?.call(done, presentation.slides.length);
    }
    if (archive.isEmpty) throw RainException('没有成功下载任何页面');
    final zipped = Uint8List.fromList(ZipEncoder().encode(archive));
    return _saveBytes(
      zipped,
      '${_safeName(presentation.title)}.zip',
      mime: 'application/zip',
      image: false,
    );
  }

  /// 图片版 PPTX：每页图片铺满 16:9 幻灯片。
  static Future<String> exportPptx(
    Presentation presentation,
    Future<Uint8List?> Function(String url) downloader, {
    void Function(int done, int total)? onProgress,
  }) async {
    if (presentation.slides.isEmpty) throw RainException('课件没有页面');
    final images = <_SlideImage>[];
    for (var i = 0; i < presentation.slides.length; i++) {
      final slide = presentation.slides[i];
      final url = slide.bestImage;
      if (url == null) continue;
      final bytes = await downloader(url);
      if (bytes == null) continue;
      images.add(_SlideImage(index: i + 1, bytes: bytes));
      onProgress?.call(images.length, presentation.slides.length);
    }
    if (images.isEmpty) throw RainException('没有成功下载任何页面');

    final width = presentation.width > 0 ? presentation.width.round() : 1280;
    final height = presentation.height > 0 ? presentation.height.round() : 720;
    final bytes = buildPptxBytes(
      title: presentation.title,
      jpegPages: images.map((e) => e.bytes).toList(),
      widthPx: width,
      heightPx: height,
    );
    return _saveBytes(
      bytes,
      '${_safeName(presentation.title)}.pptx',
      mime: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      image: false,
    );
  }

  /// 纯函数版本：把页面 JPEG 组装成 PPTX 字节，便于单元测试。
  static Uint8List buildPptxBytes({
    required String title,
    required List<Uint8List> jpegPages,
    int widthPx = 1280,
    int heightPx = 720,
  }) {
    if (jpegPages.isEmpty) throw RainException('没有可导出的页面');
    final builder = _PptxBuilder(
      slideWidthEmu: (widthPx * 9525),
      slideHeightEmu: (heightPx * 9525),
    );
    for (var i = 0; i < jpegPages.length; i++) {
      builder.addImageSlide(i + 1, jpegPages[i]);
    }
    return builder.build(title: title);
  }

  /// 统一的保存入口，优先级：
  /// 1. 设置里手动选的目录；
  /// 2. Android 公共目录（图片进相册 Pictures/雨课堂助手，其它进 Download/雨课堂助手）；
  /// 3. 应用文档目录 exports（iOS 默认，可在「文件」App 里看到）。
  static Future<String> _saveBytes(
    Uint8List bytes,
    String name, {
    required String mime,
    required bool image,
  }) async {
    final custom = StoragePrefs.customDir;
    if (custom != null && custom.isNotEmpty) {
      try {
        final dir = Directory(custom);
        if (!await dir.exists()) await dir.create(recursive: true);
        final file = File('${dir.path}/$name');
        await file.writeAsBytes(bytes, flush: true);
        return file.path;
      } catch (_) {
        // 自定义目录不可写，继续走默认方案
      }
    }

    if (Platform.isAndroid || Platform.isIOS) {
      final saved = image
          ? await MediaStore.saveImage(bytes, name)
          : await MediaStore.saveFile(bytes, name, mime);
      if (saved != null && saved.isNotEmpty) return saved;
    }

    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/exports');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final file = File('${dir.path}/$name');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  static String _safeName(String input) {
    final cleaned = input.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_').trim();
    if (cleaned.isEmpty) return '课件';
    return cleaned.length > 40 ? cleaned.substring(0, 40) : cleaned;
  }
}

class _SlideImage {
  _SlideImage({required this.index, required this.bytes});

  final int index;
  final Uint8List bytes;
}

/// 最小可用的 PPTX 生成器：只写入图片页，产出 Office 能识别的完整包。
class _PptxBuilder {
  _PptxBuilder({required this.slideWidthEmu, required this.slideHeightEmu});

  final int slideWidthEmu;
  final int slideHeightEmu;
  final List<MapEntry<int, Uint8List>> _slides = [];

  void addImageSlide(int pageNumber, Uint8List jpegBytes) {
    _slides.add(MapEntry(pageNumber, jpegBytes));
  }

  Uint8List build({required String title}) {
    final archive = Archive();
    void add(String name, String content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    void addBytes(String name, Uint8List bytes) {
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    add('[Content_Types].xml', _contentTypesXml());
    add('_rels/.rels', _rootRelsXml());
    add('docProps/core.xml', _coreXml(title));
    add('docProps/app.xml', _appXml());
    add('ppt/presentation.xml', _presentationXml());
    add('ppt/_rels/presentation.xml.rels', _presentationRelsXml());
    add('ppt/theme/theme1.xml', _themeXml());
    add('ppt/slideMasters/slideMaster1.xml', _slideMasterXml());
    add('ppt/slideMasters/_rels/slideMaster1.xml.rels', _slideMasterRelsXml());
    add('ppt/slideLayouts/slideLayout1.xml', _slideLayoutXml());
    add('ppt/slideLayouts/_rels/slideLayout1.xml.rels', _slideLayoutRelsXml());

    for (var i = 0; i < _slides.length; i++) {
      final pageNumber = _slides[i].key;
      final jpeg = _slides[i].value;
      add('ppt/slides/slide${i + 1}.xml', _slideXml(i + 1, pageNumber));
      add('ppt/slides/_rels/slide${i + 1}.xml.rels', _slideRelsXml(i + 1));
      addBytes('ppt/media/image${i + 1}.jpg', jpeg);
    }

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  String _contentTypesXml() {
    final buffer = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..writeln('<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">')
      ..writeln('<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>')
      ..writeln('<Default Extension="xml" ContentType="application/xml"/>')
      ..writeln('<Default Extension="jpg" ContentType="image/jpeg"/>')
      ..writeln('<Override PartName="/ppt/presentation.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>')
      ..writeln('<Override PartName="/ppt/slideMasters/slideMaster1.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>')
      ..writeln('<Override PartName="/ppt/slideLayouts/slideLayout1.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>')
      ..writeln('<Override PartName="/ppt/theme/theme1.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>')
      ..writeln('<Override PartName="/docProps/core.xml" '
          'ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>')
      ..writeln('<Override PartName="/docProps/app.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>');
    for (var i = 1; i <= _slides.length; i++) {
      buffer.writeln('<Override PartName="/ppt/slides/slide$i.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>');
    }
    buffer.writeln('</Types>');
    return buffer.toString();
  }

  String _rootRelsXml() => '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/>
<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
<Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>
</Relationships>''';

  String _coreXml(String title) => '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
<dc:title>${_escape(title)}</dc:title>
<dc:creator>雨课堂助手</dc:creator>
</cp:coreProperties>''';

  String _appXml() => '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties" xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes">
<Application>雨课堂助手</Application>
<Slides>${_slides.length}</Slides>
</Properties>''';

  String _presentationXml() {
    final buffer = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..writeln('<p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
          'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
          'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">')
      ..writeln('<p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>')
      ..writeln('<p:sldIdLst>');
    for (var i = 1; i <= _slides.length; i++) {
      buffer.writeln('<p:sldId id="${255 + i}" r:id="rId${i + 1}"/>');
    }
    buffer
      ..writeln('</p:sldIdLst>')
      ..writeln('<p:sldSz cx="$slideWidthEmu" cy="$slideHeightEmu"/>')
      ..writeln('<p:notesSz cx="6858000" cy="9144000"/>')
      ..writeln('</p:presentation>');
    return buffer.toString();
  }

  String _presentationRelsXml() {
    final buffer = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..writeln('<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">')
      ..writeln('<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="slideMasters/slideMaster1.xml"/>');
    for (var i = 1; i <= _slides.length; i++) {
      buffer.writeln('<Relationship Id="rId${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide$i.xml"/>');
    }
    buffer.writeln('</Relationships>');
    return buffer.toString();
  }

  String _slideMasterXml() => '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>
<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>
<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>
</p:sldMaster>''';

  String _slideMasterRelsXml() => '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" Target="../theme/theme1.xml"/>
</Relationships>''';

  String _slideLayoutXml() => '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" type="blank" preserve="1">
<p:cSld name="Blank"><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/></p:spTree></p:cSld>
<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
</p:sldLayout>''';

  String _slideLayoutRelsXml() => '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" Target="../slideMasters/slideMaster1.xml"/>
</Relationships>''';

  String _slideXml(int slideNumber, int pageNumber) {
    return '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">
<p:cSld><p:spTree>
<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>
<p:pic>
<p:nvPicPr><p:cNvPr id="2" name="第$pageNumber页"/><p:cNvPicPr><a:picLocks noChangeAspect="1"/></p:cNvPicPr><p:nvPr/></p:nvPicPr>
<p:blipFill><a:blip r:embed="rId2"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>
<p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$slideWidthEmu" cy="$slideHeightEmu"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr>
</p:pic>
</p:spTree></p:cSld>
<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
</p:sld>''';
  }

  String _slideRelsXml(int slideNumber) => '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" Target="../slideLayouts/slideLayout1.xml"/>
<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/image$slideNumber.jpg"/>
</Relationships>''';

  String _themeXml() => '''
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" name="雨课堂助手">
<a:themeElements>
<a:clrScheme name="Office">
<a:dk1><a:sysClr val="windowText" lastClr="000000"/></a:dk1>
<a:lt1><a:sysClr val="window" lastClr="FFFFFF"/></a:lt1>
<a:dk2><a:srgbClr val="44546A"/></a:dk2>
<a:lt2><a:srgbClr val="E7E6E6"/></a:lt2>
<a:accent1><a:srgbClr val="4472C4"/></a:accent1>
<a:accent2><a:srgbClr val="ED7D31"/></a:accent2>
<a:accent3><a:srgbClr val="A5A5A5"/></a:accent3>
<a:accent4><a:srgbClr val="FFC000"/></a:accent4>
<a:accent5><a:srgbClr val="5B9BD5"/></a:accent5>
<a:accent6><a:srgbClr val="70AD47"/></a:accent6>
<a:hlink><a:srgbClr val="0563C1"/></a:hlink>
<a:folHlink><a:srgbClr val="954F72"/></a:folHlink>
</a:clrScheme>
<a:fontScheme name="Office"><a:majorFont><a:latin typeface="Calibri"/><a:ea typeface=""/></a:majorFont><a:minorFont><a:latin typeface="Calibri"/><a:ea typeface=""/></a:minorFont></a:fontScheme>
<a:fmtScheme name="Office"><a:fillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:fillStyleLst><a:lnStyleLst><a:ln w="6350"><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:ln></a:lnStyleLst><a:effectStyleLst><a:effectStyle><a:effectLst/></a:effectStyle></a:effectStyleLst><a:bgFillStyleLst><a:solidFill><a:schemeClr val="phClr"/></a:solidFill></a:bgFillStyleLst></a:fmtScheme>
</a:themeElements>
</a:theme>''';

  static String _escape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}
