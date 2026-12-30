import 'editor.dart';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:image/image.dart' as img;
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
  Color bg = Colors.white;
  Color fg = Colors.black;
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

int median(Iterable<int> v) {
  final l = v.toList()..sort();
  return l[l.length ~/ 2];
}

double lum(num r, num g, num b) => 0.299 * r + 0.587 * g + 0.114 * b;

// Lấy màu nền từ viền khung chữ, màu chữ từ các điểm khác biệt nhất bên trong
void sampleColors(img.Image src, Bubble b) {
  final x0 = b.rect.left.floor().clamp(0, src.width - 1);
  final y0 = b.rect.top.floor().clamp(0, src.height - 1);
  final x1 = b.rect.right.ceil().clamp(0, src.width - 1);
  final y1 = b.rect.bottom.ceil().clamp(0, src.height - 1);
  if (x1 <= x0 || y1 <= y0) return;
  final border = <img.Pixel>[];
  for (var x = x0; x <= x1; x++) {
    border.add(src.getPixel(x, y0));
    border.add(src.getPixel(x, y1));
  }
  for (var y = y0; y <= y1; y++) {
    border.add(src.getPixel(x0, y));
    border.add(src.getPixel(x1, y));
  }
  final r = median(border.map((p) => p.r.toInt()));
  final g = median(border.map((p) => p.g.toInt()));
  final bl = median(border.map((p) => p.b.toInt()));
  b.bg = Color.fromARGB(255, r, g, bl);
  final bgLum = lum(r, g, bl);
  final dark = bgLum > 128;
  final ink = <img.Pixel>[];
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      final p = src.getPixel(x, y);
      final l = lum(p.r, p.g, p.b);
      if (dark ? l < bgLum - 60 : l > bgLum + 60) ink.add(p);
    }
  }
  if (ink.isEmpty) {
    b.fg = dark ? Colors.black : Colors.white;
    return;
  }
  int avg(int Function(img.Pixel) f) =>
      ink.map(f).reduce((a, c) => a + c) ~/ ink.length;
  b.fg = Color.fromARGB(255, avg((p) => p.r.toInt()),
      avg((p) => p.g.toInt()), avg((p) => p.b.toInt()));
}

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
        final tmpDir = await getTemporaryDirectory();
        final ocr = TextRecognizer(script: script);
        final translator = OnDeviceTranslator(
            sourceLanguage: source,
            targetLanguage: TranslateLanguage.vietnamese);
        final result = <ComicPage>[];
        try {
          for (var i = 0; i < files.length; i++) {
            setState(() => status = 'Đang dịch ảnh ${i + 1}/${files.length}');
            final src = img.bakeOrientation(
                img.decodeImage(await files[i].readAsBytes())!);
            final scale = src.width < 1600 ? 2.0 : 1.0;
            final prep = img.grayscale(img.copyResize(src,
                width: (src.width * scale).round()));
            img.adjustColor(prep, contrast: 1.3);
            final tmpPath = '${tmpDir.path}/ocr_$i.png';
            await File(tmpPath).writeAsBytes(img.encodePng(prep));
            final found =
                await ocr.processImage(InputImage.fromFilePath(tmpPath));
            final bubbles = <Bubble>[];
            for (final b in found.blocks) {
              final joined = source == TranslateLanguage.japanese ||
                      source == TranslateLanguage.chinese
                  ? b.text.replaceAll('\n', '')
                  : b.text.replaceAll('\n', ' ');
              final r = b.boundingBox;
              final rect = Rect.fromLTWH(r.left / scale, r.top / scale,
                  r.width / scale, r.height / scale);
              final bubble = Bubble(
                  rect, joined, await translator.translateText(joined));
              sampleColors(src, bubble);
              bubbles.add(bubble);
            }
            result.add(ComicPage(files[i], bubbles));
          }
        } finally {
          await ocr.close();
          await translator.close();
        }
        setState(() => pages = result);
      });

  Future<Uint8List> render(ComicPage page) async {
    final codec =
        await ui.instantiateImageCodec(await page.file.readAsBytes());
    final image = (await codec.getNextFrame()).image;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(image, Offset.zero, Paint());
    for (final b in page.bubbles) {
      final value = b.text.text.trim();
      if (value.isEmpty) continue; // để trống = giữ nguyên chữ gốc
      final box = b.rect.inflate(2);
      canvas.drawRect(box, Paint()..color = b.bg);
      var size = (box.height / 2).clamp(8.0, 60.0);
      late TextPainter painter;
      while (true) {
        painter = TextPainter(
          text: TextSpan(
              text: value,
              style: TextStyle(
                  color: b.fg, fontSize: size, height: 1.15)),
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
            OutlinedButton(
              onPressed: busy
                  ? null
                  : () async {
                      await Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) =>
                                  Editor(page: page, lang: lang)));
                      setState(() {});
                    },
              child: const Text('Khoanh / sửa vùng chữ'),
            ),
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
