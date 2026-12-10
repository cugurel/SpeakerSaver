import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'engine/engine.dart' as engine;
import 'engine/wav.dart';
import 'models.dart';

class AppException implements Exception {
  final String message;
  AppException(this.message);
  @override
  String toString() => message;
}

class Speaker {
  final String id;
  String name;
  double sampleSeconds;
  final DateTime createdAt;
  List<Float32List> embeddings;

  Speaker(this.id, this.name, this.sampleSeconds, this.createdAt, this.embeddings);

  int get sampleCount => embeddings.length;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'sample_seconds': sampleSeconds,
        'created_at': createdAt.millisecondsSinceEpoch,
        'embeddings': [for (final e in embeddings) base64Encode(e.buffer.asUint8List())],
      };

  factory Speaker.fromJson(Map<String, dynamic> j) => Speaker(
        j['id'],
        j['name'],
        (j['sample_seconds'] as num).toDouble(),
        DateTime.fromMillisecondsSinceEpoch(j['created_at']),
        [
          for (final s in j['embeddings'] as List)
            Float32List.view(Uint8List.fromList(base64Decode(s)).buffer)
        ],
      );
}

class Segment {
  final double start;
  final double end;
  String speaker;
  final String text;
  final double? confidence;
  Segment(this.start, this.end, this.speaker, this.text, this.confidence);

  factory Segment.fromJson(Map<String, dynamic> j) => Segment(
        (j['start'] as num).toDouble(),
        (j['end'] as num).toDouble(),
        j['speaker'],
        j['text'],
        (j['confidence'] as num?)?.toDouble(),
      );

  Map<String, dynamic> toJson() =>
      {'start': start, 'end': end, 'speaker': speaker, 'text': text, 'confidence': confidence};
}

class Transcription {
  final String id;
  String title;
  String status; // queued | processing | done | error
  double progress = 0;
  String stage = '';
  final DateTime createdAt;
  double? duration;
  String? error;
  List<Segment> segments;
  final String audioPath;

  Transcription({
    required this.id,
    required this.title,
    required this.status,
    required this.createdAt,
    required this.audioPath,
    this.duration,
    this.error,
    List<Segment>? segments,
  }) : segments = segments ?? [];

  bool get isActive => status == 'queued' || status == 'processing';

  List<String> get speakers {
    final s = <String>[];
    for (final x in segments) {
      if (!s.contains(x.speaker)) s.add(x.speaker);
    }
    return s;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'status': status,
        'created_at': createdAt.millisecondsSinceEpoch,
        'audio': audioPath.split('/').last,
        'duration': duration,
        'error': error,
        'segments': [for (final s in segments) s.toJson()],
      };

  factory Transcription.fromJson(Map<String, dynamic> j, String recordingsDir) => Transcription(
        id: j['id'],
        title: j['title'],
        status: j['status'],
        createdAt: DateTime.fromMillisecondsSinceEpoch(j['created_at']),
        audioPath: '$recordingsDir/${j['audio']}',
        duration: (j['duration'] as num?)?.toDouble(),
        error: j['error'],
        segments: [for (final s in j['segments'] as List) Segment.fromJson(s)],
      );
}

String _newId() {
  final r = math.Random();
  return DateTime.now().millisecondsSinceEpoch.toRadixString(36) +
      List.generate(4, (_) => r.nextInt(36).toRadixString(36)).join();
}

/// Tüm veriler telefonda saklanır; işlemler telefonda, arka plan isolate'inde yapılır.
class Repo extends ChangeNotifier {
  Repo._();
  static final Repo instance = Repo._();

  late Directory _root;
  late Directory _speakersDir;
  late Directory _recDir;
  late File _speakersFile;
  late File _jobsFile;

  final List<Speaker> _speakers = [];
  final List<Transcription> _jobs = [];
  final List<String> _queue = [];
  bool _running = false;

  Future<void> load() async {
    _root = Directory('${(await getApplicationDocumentsDirectory()).path}/KonusmaYazici');
    _speakersDir = Directory('${_root.path}/kisiler');
    _recDir = Directory('${_root.path}/kayitlar');
    for (final d in [_root, _speakersDir, _recDir]) {
      await d.create(recursive: true);
    }
    _speakersFile = File('${_root.path}/kisiler.json');
    _jobsFile = File('${_root.path}/kayitlar.json');
    if (_speakersFile.existsSync()) {
      final l = jsonDecode(await _speakersFile.readAsString()) as List;
      _speakers.addAll(l.map((e) => Speaker.fromJson(e)));
    }
    if (_jobsFile.existsSync()) {
      final l = jsonDecode(await _jobsFile.readAsString()) as List;
      _jobs.addAll(l.map((e) => Transcription.fromJson(e, _recDir.path)));
    }
    // Uygulama kapanınca yarım kalan işleri yeniden sıraya al
    for (final j in _jobs.where((j) => j.isActive)) {
      j.status = 'queued';
      _queue.add(j.id);
    }
  }

  Future<void> _saveSpeakers() =>
      _speakersFile.writeAsString(jsonEncode([for (final s in _speakers) s.toJson()]));
  Future<void> _saveJobs() =>
      _jobsFile.writeAsString(jsonEncode([for (final j in _jobs) j.toJson()]));

  /// Uygulama açıldığında ve modeller hazır olduğunda sıradaki işleri başlatır.
  void resume() => _pump();

  // ------------------------------------------------------------ kişiler
  Future<List<Speaker>> speakers() async => List.of(_speakers);

  Future<engine.EnrollResult> _enrollClips(List<String> clips) async {
    if (!ModelManager.instance.ready) throw AppException('Önce modelleri indirin (Ayarlar).');
    final paths = ModelManager.instance.paths;
    final r = await _enrollInIsolate(paths, List.of(clips));
    if (r.embeddings.isEmpty) {
      throw AppException('Kayıtlarda konuşma algılanamadı. Mikrofona daha yakın konuşun.');
    }
    return r;
  }

  Future<void> _keepClips(String speakerId, List<String> clips) async {
    final dir = Directory('${_speakersDir.path}/$speakerId');
    await dir.create(recursive: true);
    var n = dir.listSync().length;
    for (final c in clips) {
      await File(c).copy('${dir.path}/ornek_${(n++).toString().padLeft(3, '0')}.wav');
    }
  }

  Future<Speaker> addSpeaker(String name, List<String> clips) async {
    name = name.trim();
    if (_speakers.any((s) => s.name.toLowerCase() == name.toLowerCase())) {
      throw AppException("'$name' adında bir kişi zaten var");
    }
    final r = await _enrollClips(clips);
    if (r.speechSeconds < 6) {
      throw AppException(
          'Toplam konuşma çok kısa (${r.speechSeconds.round()} sn). Biraz daha cümle okuyun.');
    }
    final s = Speaker(_newId(), name, r.speechSeconds, DateTime.now(), r.embeddings);
    await _keepClips(s.id, clips);
    _speakers.add(s);
    await _saveSpeakers();
    notifyListeners();
    return s;
  }

  Future<Speaker> addSamples(String id, List<String> clips) async {
    final s = _speakers.firstWhere((s) => s.id == id);
    final r = await _enrollClips(clips);
    await _keepClips(s.id, clips);
    s.embeddings = [...s.embeddings, ...r.embeddings];
    s.sampleSeconds += r.speechSeconds;
    await _saveSpeakers();
    notifyListeners();
    return s;
  }

  Future<void> deleteSpeaker(String id) async {
    _speakers.removeWhere((s) => s.id == id);
    final dir = Directory('${_speakersDir.path}/$id');
    if (dir.existsSync()) await dir.delete(recursive: true);
    await _saveSpeakers();
    notifyListeners();
  }

  // ------------------------------------------------------------ kayıtlar
  Future<List<Transcription>> transcriptions() async =>
      List.of(_jobs)..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  Future<Transcription> transcription(String id) async {
    final j = _jobs.where((j) => j.id == id);
    if (j.isEmpty) throw AppException('Kayıt bulunamadı');
    return j.first;
  }

  /// Kaydı telefondaki kayıtlar klasörüne kopyalar ve işleme sırasına ekler.
  Future<Transcription> upload(String filePath, String title) async {
    final id = _newId();
    final dest = '${_recDir.path}/$id.wav';
    await File(filePath).copy(dest);
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final j = Transcription(
      id: id,
      title: title.trim().isNotEmpty
          ? title.trim()
          : 'Kayıt ${two(now.day)}.${two(now.month)}.${now.year} ${two(now.hour)}:${two(now.minute)}',
      status: 'queued',
      createdAt: now,
      audioPath: dest,
    );
    _jobs.add(j);
    _queue.add(id);
    await _saveJobs();
    notifyListeners();
    _pump();
    return j;
  }

  /// Hata almış bir kaydı yeniden işleme sırasına koyar.
  Future<void> retry(String id) async {
    final j = await transcription(id);
    if (j.isActive) return;
    j
      ..status = 'queued'
      ..error = null
      ..progress = 0;
    _queue.add(id);
    await _saveJobs();
    notifyListeners();
    _pump();
  }

  Future<Transcription> renameLabel(String id, String oldName, String newName) async {
    final j = await transcription(id);
    for (final s in j.segments) {
      if (s.speaker == oldName) s.speaker = newName;
    }
    await _saveJobs();
    notifyListeners();
    return j;
  }

  Future<void> deleteTranscription(String id) async {
    final j = await transcription(id);
    if (j.status == 'processing') throw AppException('İşlenmekte olan kayıt silinemez');
    _queue.remove(id);
    _jobs.remove(j);
    final f = File(j.audioPath);
    if (f.existsSync()) await f.delete();
    await _saveJobs();
    notifyListeners();
  }

  /// Telefonda kullanılan toplam alan (kayıtlar + ses örnekleri).
  int storageBytes() {
    var n = 0;
    for (final f in _root.listSync(recursive: true)) {
      if (f is File) n += f.lengthSync();
    }
    return n;
  }

  // ------------------------------------------------------------ işleme
  Future<void> _pump() async {
    if (_running || _queue.isEmpty || !ModelManager.instance.ready) return;
    _running = true;
    await WakelockPlus.enable(); // işlem sürerken ekran kapanmasın
    try {
      while (_queue.isNotEmpty) {
        final id = _queue.removeAt(0);
        final job = _jobs.where((j) => j.id == id).firstOrNull;
        if (job == null) continue;
        await _process(job);
      }
    } finally {
      _running = false;
      await WakelockPlus.disable();
    }
  }

  Future<void> _process(Transcription job) async {
    job
      ..status = 'processing'
      ..progress = 0
      ..stage = 'Başlıyor'
      ..error = null;
    notifyListeners();
    final paths = ModelManager.instance.paths;
    final known = [
      for (final s in _speakers)
        if (s.embeddings.isNotEmpty) engine.KnownSpeaker(s.name, engine.meanEmbedding(s.embeddings))
    ];
    final audio = job.audioPath;
    final port = ReceivePort();
    final sub = port.listen((m) {
      final (double p, String stage) = m as (double, String);
      job
        ..progress = p
        ..stage = stage;
      notifyListeners();
    });
    final send = port.sendPort;
    try {
      final result = await _transcribeInIsolate(paths, audio, known, send);
      job
        ..segments = [for (final s in result) Segment.fromJson(s)]
        ..duration = _wavSeconds(audio)
        ..status = 'done'
        ..progress = 1
        ..stage = 'Tamamlandı';
    } catch (e) {
      job
        ..status = 'error'
        ..error = e.toString();
    } finally {
      await sub.cancel();
      port.close();
      await _saveJobs();
      notifyListeners();
    }
  }

  double? _wavSeconds(String path) {
    try {
      final r = WavReader.open(path);
      final d = r.durationSeconds;
      r.close();
      return d;
    } catch (_) {
      return null;
    }
  }
}

// Arka plan isolate'ine sadece gönderilebilir veriler gitsin diye bu
// fonksiyonlar üst düzeyde tanımlı (sınıf içindeki closure'lar ekran
// nesnelerini de yakalayıp hata verebiliyor).
Future<engine.EnrollResult> _enrollInIsolate(engine.ModelPaths paths, List<String> clips) =>
    Isolate.run(() => engine.enroll(paths, clips));

Future<List<Map<String, dynamic>>> _transcribeInIsolate(
  engine.ModelPaths paths,
  String audio,
  List<engine.KnownSpeaker> known,
  SendPort send,
) =>
    Isolate.run(() {
      var last = DateTime(0);
      return engine.transcribe(paths, audio, known, progress: (p, s) {
        final now = DateTime.now();
        if (now.difference(last).inMilliseconds > 300 || p >= 1) {
          last = now;
          send.send((p, s));
        }
      });
    });
