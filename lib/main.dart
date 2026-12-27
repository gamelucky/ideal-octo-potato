import 'dart:io';
import 'dart:ui' as ui;
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

void main() => runApp(MaterialApp(
      title: 'Dịch truyện',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF2448A8)),
      home: const Home(),
    ));

class Bubble {
  Bubble(this.rect, this.source, String vi)
      : text = TextEditingController(text: vi);
  final Rect rect;
  final String source;
  final TextEditingController text;
}

class ComicPage {
  ComicPage(this.file, this.bubbles);
  final XFile file;
  final List<Bubble> bubbles;
}

const langs = {
  'Tiếng Anh': (TextRecognitionScript.latin, TranslateLanguage.english),
  'Tiếng Nhật': (TextRecognitionScript.japanese, TranslateLanguage.japanese),
  'Tiếng Hàn': (TextRecognitionScript.korean, TranslateLanguage.korean),
  'Tiếng Trung': (TextRecognitionScript.chinese, TranslateLanguage.chinese),
};

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  String lang = 'Tiếng Anh';
  List<XFile> files = [];
  List<ComicPage> pages = [];
  String? status;

  Future<void> run(Future<void> Function() job) async {
    try {
      await job();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Không thực hiện được: $e. Hãy thử lại.')));
      }
    }
    if (mounted) setState(() => status = null);
  }

  Future<void> pick() async {
    final picked = await ImagePicker().pickMultiImage();
    if (picked.isNotEmpty) {
      setState(() {
        files = picked;
        pages = [];
      });
    }
  }

  Future<void> translate() => run(() async {
        final (script, source) = langs[lang]!;
        setState(() => status = 'Đang tải gói ngôn ngữ (chỉ lần đầu)...');
        final models = OnDeviceTranslatorModelManager();
        for (final l in [source, TranslateLanguage.vietnamese]) {
          if (!await models.isModelDownloaded(l.bcpCode)) {
            await models.downloadModel(l.bcpCode, isWifiRequired: false);
          }
        }
        final ocr = TextRecognizer(script: script);
        final translator = OnDeviceTranslator(
            sourceLanguage: source,
            targetLanguage: TranslateLanguage.vietnamese);
        final result = <ComicPage>[];
        try {
          for (var i = 0; i < files.length; i++) {
            setState(() => status = 'Đang dịch ảnh ${i + 1}/${files.length}');
            final found = await ocr
                .processImage(InputImage.fromFilePath(files[i].path));
            final bubbles = <Bubble>[];
            for (final b in found.blocks) {
              final joined = source == TranslateLanguage.japanese ||
                      source == TranslateLanguage.chinese
                  ? b.text.replaceAll('\n', '')
                  : b.text.replaceAll('\n', ' ');
              bubbles.add(Bubble(b.boundingBox, joined,
                  await translator.translateText(joined)));
            }
            result.add(ComicPage(files[i], bubbles));
          }
        } finally {
          await ocr.close();
          await translator.close();
        }
        setState(() => pages = result);
      });

  Future<List<int>> render(ComicPage page) async {
    final codec =
        await ui.instantiateImageCodec(await page.file.readAsBytes());
    final image = (await codec.getNextFrame()).image;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(image, Offset.zero, Paint());
    for (final b in page.bubbles) {
      final value = b.text.text.trim();
      if (value.isEmpty) continue; // để trống = giữ nguyên chữ gốc
      final box = b.rect.inflate(4);
      canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(8)),
          Paint()..color = Colors.white);
      var size = (box.height / 2).clamp(8.0, 60.0);
      late TextPainter painter;
      while (true) {
        painter = TextPainter(
          text: TextSpan(
              text: value,
              style: TextStyle(
                  color: Colors.black, fontSize: size, height: 1.15)),
          textAlign: TextAlign.center,
          textDirection: TextDirection.ltr,
        )..layout(minWidth: box.width, maxWidth: box.width);
        if (painter.height <= box.height || size <= 8) break;
        size -= 1;
      }
      painter.paint(
          canvas, Offset(box.left, box.center.dy - painter.height / 2));
    }
    final out =
        await recorder.endRecording().toImage(image.width, image.height);
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    out.dispose();
    return data!.buffer.asUint8List();
  }

  Future<void> export() => run(() async {
        final dir = await getTemporaryDirectory();
        final zip = Archive();
        List<int> last = [];
        for (var i = 0; i < pages.length; i++) {
          setState(() => status = 'Đang vẽ ảnh ${i + 1}/${pages.length}');
          last = await render(pages[i]);
          zip.addFile(ArchiveFile('trang_${i + 1}_vi.png', last.length, last));
        }
        final single = pages.length == 1;
        final out = File(
            '${dir.path}/${single ? 'trang_vi.png' : 'truyen_vi.zip'}');
        await out.writeAsBytes(single ? last : ZipEncoder().encode(zip)!);
        await Share.shareXFiles([XFile(out.path)]);
      });

  @override
  Widget build(BuildContext context) {
    final busy = status != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Dịch truyện')),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          DropdownButtonFormField<String>(
            value: lang,
            decoration: const InputDecoration(labelText: 'Ngôn ngữ gốc'),
            items: [
              for (final k in langs.keys)
                DropdownMenuItem(value: k, child: Text(k))
            ],
            onChanged: busy ? null : (v) => setState(() => lang = v!),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
              onPressed: busy ? null : pick,
              child: Text(files.isEmpty
                  ? 'Chọn ảnh'
                  : 'Đã chọn ${files.length} ảnh')),
          FilledButton(
              onPressed: busy || files.isEmpty ? null : translate,
              child: const Text('Dịch')),
          if (busy) ...[const LinearProgressIndicator(), Text(status!)],
          for (final page in pages) ...[
            const SizedBox(height: 24),
            Image.file(File(page.file.path)),
            if (page.bubbles.isEmpty) const Text('Không tìm thấy chữ.'),
            for (final b in page.bubbles)
              TextField(
                controller: b.text,
                maxLines: null,
                decoration: InputDecoration(helperText: b.source),
              ),
          ],
          if (pages.isNotEmpty)
            FilledButton(
                onPressed: busy ? null : export,
                child: Text(pages.length == 1 ? 'Xuất ảnh' : 'Xuất file ZIP')),
        ]),
      ),
    );
  }
}
