import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'engine/engine.dart';

class ModelFile {
  final String name;
  final String url;
  final int approxBytes;
  const ModelFile(this.name, this.url, this.approxBytes);
}

class WhisperOption {
  final String id;
  final String label;
  final String description;
  final List<ModelFile> files;
  const WhisperOption(this.id, this.label, this.description, this.files);

  int get bytes => files.fold(0, (a, f) => a + f.approxBytes);
}

const _hf = 'https://huggingface.co/csukuangfj';
const _gh = 'https://github.com/k2-fsa/sherpa-onnx/releases/download';

const _vad = ModelFile('silero_vad.onnx', '$_gh/asr-models/silero_vad.onnx', 643854);
const _speaker = ModelFile('wespeaker_en_voxceleb_resnet34.onnx',
    '$_gh/speaker-recongition-models/wespeaker_en_voxceleb_resnet34.onnx', 26534404);

WhisperOption _whisper(String id, String label, String desc, int enc, int dec) => WhisperOption(
      id,
      label,
      desc,
      [
        ModelFile('$id-encoder.int8.onnx',
            '$_hf/sherpa-onnx-whisper-$id/resolve/main/$id-encoder.int8.onnx', enc),
        ModelFile('$id-decoder.int8.onnx',
            '$_hf/sherpa-onnx-whisper-$id/resolve/main/$id-decoder.int8.onnx', dec),
        ModelFile('$id-tokens.txt', '$_hf/sherpa-onnx-whisper-$id/resolve/main/$id-tokens.txt', 816730),
      ],
    );

final whisperOptions = [
  _whisper('small', 'Standart (önerilen)',
      'Whisper small • iyi Türkçe doğruluk, makul hız', 112442483, 262226114),
  _whisper('turbo', 'Yüksek doğruluk',
      'Whisper large-v3-turbo • en iyi sonuç, daha yavaş ve 1 GB', 674700000, 361100000),
];

String formatBytes(num b) {
  if (b >= 1e9) return '${(b / 1e9).toStringAsFixed(1)} GB';
  if (b >= 1e6) return '${(b / 1e6).toStringAsFixed(0)} MB';
  return '${(b / 1e3).toStringAsFixed(0)} KB';
}

/// Modelleri telefona bir kez indirir ve yerlerini bilir.
class ModelManager extends ChangeNotifier {
  ModelManager._();
  static final ModelManager instance = ModelManager._();

  late Directory _dir;
  String whisperId = 'small';
  bool downloading = false;
  double progress = 0;
  String? status;
  String? error;
  bool _cancel = false;

  WhisperOption get whisper => whisperOptions.firstWhere((o) => o.id == whisperId);

  Future<void> load() async {
    _dir = Directory('${(await getApplicationSupportDirectory()).path}/models');
    await _dir.create(recursive: true);
    final p = await SharedPreferences.getInstance();
    whisperId = p.getString('whisperModel') ?? 'small';
  }

  List<ModelFile> _filesFor(WhisperOption w) => [_vad, _speaker, ...w.files];

  bool _has(ModelFile f) => File('${_dir.path}/${f.name}').existsSync();

  bool isInstalled(WhisperOption w) => _filesFor(w).every(_has);
  bool get ready => isInstalled(whisper);

  ModelPaths get paths {
    String p(ModelFile f) => '${_dir.path}/${f.name}';
    final w = whisper.files;
    return ModelPaths(
      vad: p(_vad),
      speaker: p(_speaker),
      whisperEncoder: p(w[0]),
      whisperDecoder: p(w[1]),
      whisperTokens: p(w[2]),
    );
  }

  int installedBytes() {
    var n = 0;
    for (final f in _dir.listSync()) {
      if (f is File) n += f.lengthSync();
    }
    return n;
  }

  Future<void> select(String id) async {
    whisperId = id;
    final p = await SharedPreferences.getInstance();
    await p.setString('whisperModel', id);
    notifyListeners();
  }

  void cancel() => _cancel = true;

  /// Eksik model dosyalarını indirir. Yarım kalan indirmeler baştan alınır.
  Future<bool> download(WhisperOption w) async {
    if (downloading) return false;
    final missing = _filesFor(w).where((f) => !_has(f)).toList();
    if (missing.isEmpty) return true;
    downloading = true;
    _cancel = false;
    error = null;
    progress = 0;
    final total = missing.fold<int>(0, (a, f) => a + f.approxBytes);
    var done = 0;
    notifyListeners();
    final client = http.Client();
    try {
      for (final f in missing) {
        status = '${f.name} indiriliyor';
        notifyListeners();
        final part = File('${_dir.path}/${f.name}.part');
        final resp = await client.send(http.Request('GET', Uri.parse(f.url)));
        if (resp.statusCode != 200) {
          throw HttpException('İndirme başarısız (${resp.statusCode})');
        }
        final sink = part.openWrite();
        var got = 0;
        var lastNotify = DateTime.now();
        try {
          await for (final chunk in resp.stream) {
            if (_cancel) throw const HttpException('İptal edildi');
            sink.add(chunk);
            got += chunk.length;
            if (DateTime.now().difference(lastNotify).inMilliseconds > 200) {
              lastNotify = DateTime.now();
              progress = ((done + got) / total).clamp(0.0, 1.0);
              notifyListeners();
            }
          }
        } finally {
          await sink.close();
        }
        await part.rename('${_dir.path}/${f.name}');
        done += f.approxBytes;
      }
      progress = 1;
      status = null;
      return true;
    } catch (e) {
      error = e is HttpException ? e.message : 'İnternet bağlantısını kontrol edin ($e)';
      return false;
    } finally {
      client.close();
      downloading = false;
      notifyListeners();
    }
  }

  Future<void> delete(WhisperOption w) async {
    for (final f in w.files) {
      final file = File('${_dir.path}/${f.name}');
      if (file.existsSync()) await file.delete();
    }
    notifyListeners();
  }
}
