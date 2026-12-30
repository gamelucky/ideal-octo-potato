import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'main.dart';

class Editor extends StatefulWidget {
  const Editor({super.key, required this.page, required this.lang});
  final ComicPage page;
  final String lang;
  @override
  State<Editor> createState() => _EditorState();
}

class _EditorState extends State<Editor> {
  img.Image? src;
  Uint8List? preview;
  bool drawing = true;
  bool busy = false;
  Offset? start;
  Rect? drag; // tính theo pixel của ảnh gốc

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    final decoded = img.bakeOrientation(
        img.decodeImage(await widget.page.file.readAsBytes())!);
    if (!mounted) return;
    setState(() {
      src = decoded;
      preview = img.encodeJpg(decoded, quality: 90);
    });
  }

  // Cắt đúng vùng đã khoanh, phóng to rồi mới nhận diện
  Future<String> readRegion(Rect r) async {
    final crop = img.copyCrop(src!,
        x: r.left.round(),
        y: r.top.round(),
        width: r.width.round(),
        height: r.height.round());
    final big = img.copyResize(crop,
        width: (crop.width * 3).clamp(200, 2000),
        interpolation: img.Interpolation.cubic);
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/crop.png');
    await file.writeAsBytes(img.encodePng(big));
    final ocr = TextRecognizer(script: langs[widget.lang]!.$1);
    try {
      final result =
          await ocr.processImage(InputImage.fromFilePath(file.path));
      final asian = widget.lang == 'Tiếng Nhật' || widget.lang == 'Tiếng Trung';
      return result.text.replaceAll('\n', asian ? '' : ' ');
    } finally {
      await ocr.close();
    }
  }

  Future<String> translate(String text) async {
    final t = OnDeviceTranslator(
        sourceLanguage: langs[widget.lang]!.$2,
        targetLanguage: TranslateLanguage.vietnamese);
    try {
      return await t.translateText(text);
    } finally {
      await t.close();
    }
  }

  Future<void> edit(Rect rect, {Bubble? old}) async {
    setState(() => busy = true);
    var source = old?.source ?? '';
    var vi = old?.text.text ?? '';
    try {
      if (old == null) {
        source = await readRegion(rect);
        if (source.isNotEmpty) vi = await translate(source);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Không đọc được vùng này. Hãy gõ chữ gốc.')));
      }
    }
    if (!mounted) return;
    setState(() => busy = false);
    final srcText = TextEditingController(text: source);
    final viText = TextEditingController(text: vi);
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sửa vùng chữ'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: srcText,
                maxLines: null,
                decoration: const InputDecoration(labelText: 'Chữ gốc')),
            TextButton(
                onPressed: () async =>
                    viText.text = await translate(srcText.text),
                child: const Text('Dịch lại')),
            TextField(
                controller: viText,
                maxLines: null,
                decoration: const InputDecoration(labelText: 'Bản dịch')),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, 'delete'),
              child: const Text('Xóa vùng')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, 'save'),
              child: const Text('Lưu')),
        ],
      ),
    );
    if (action == null || !mounted) return;
    setState(() {
      final list = widget.page.bubbles;
      if (old != null) list.remove(old);
      if (action == 'save') {
        final bubble = Bubble(rect, srcText.text, viText.text);
        sampleColors(src!, bubble);
        list.add(bubble);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Khoanh vùng chữ'), actions: [
        TextButton(
            onPressed: () => setState(() => drawing = !drawing),
            child: Text(drawing ? 'Phóng to / di chuyển' : 'Khoanh chữ')),
      ]),
      body: src == null
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(builder: (context, box) {
                final scale = box.maxWidth / src!.width;
                final size = Size(src!.width.toDouble(), src!.height.toDouble());
                Offset toImage(Offset p) => Offset(
                    (p.dx / scale).clamp(0, size.width).toDouble(),
                    (p.dy / scale).clamp(0, size.height).toDouble());
                Widget frame(Rect r, Color color, VoidCallback? onTap) =>
                    Positioned.fromRect(
                      rect: Rect.fromLTRB(r.left * scale, r.top * scale,
                          r.right * scale, r.bottom * scale),
                      child: GestureDetector(
                          onTap: onTap,
                          child: Container(
                              decoration: BoxDecoration(
                                  border:
                                      Border.all(color: color, width: 2)))),
                    );
                return InteractiveViewer(
                  constrained: false,
                  panEnabled: !drawing,
                  scaleEnabled: !drawing,
                  minScale: 1,
                  maxScale: 8,
                  child: GestureDetector(
                  onPanStart: !drawing || busy
                      ? null
                      : (d) => start = toImage(d.localPosition),
                  onPanUpdate: !drawing || busy
                      ? null
                      : (d) => setState(() => drag =
                          Rect.fromPoints(start!, toImage(d.localPosition))),
                  onPanEnd: !drawing || busy
                      ? null
                      : (_) {
                          final r = drag;
                          setState(() => drag = null);
                          if (r != null && r.width > 10 && r.height > 10) {
                            edit(r);
                          }
                        },
                  child: Stack(children: [
                    Image.memory(preview!, width: box.maxWidth),
                    for (final b in widget.page.bubbles)
                      frame(b.rect, Colors.red,
                          busy ? null : () => edit(b.rect, old: b)),
                    if (drag != null) frame(drag!, Colors.blue, null),
                  ]),
                  ),
                );
              }),
      bottomNavigationBar: busy ? const LinearProgressIndicator() : null,
    );
  }
}
