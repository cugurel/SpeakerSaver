/// Telefonda (internetsiz) çalışan konuşma -> metin + konuşmacı tanıma motoru.
///
/// - Konuşma algılama: Silero VAD (sessizlikleri atar, konuşmayı cümlelere böler)
/// - Metne çevirme: Whisper (sherpa-onnx, int8)
/// - Konuşmacı parmak izi: WeSpeaker ResNet34 (256 boyutlu vektör)
///
/// Bu dosya Flutter'a bağlı değildir; arka plan isolate'inde ve Mac'te
/// komut satırından test için çalıştırılabilir.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

import 'wav.dart';

const sampleRate = 16000;

/// Bir kişiyle eşleşmek için gereken en düşük kosinüs benzerliği.
const matchThreshold = 0.45;

/// Bilinmeyen konuşmacıları aynı kişi saymak için gereken benzerlik.
const unknownMergeThreshold = 0.50;

/// Bundan kısa parçalardan ses parmak izi çıkarılmaz.
const minEmbedSeconds = 0.8;

class ModelPaths {
  final String vad;
  final String speaker;
  final String whisperEncoder;
  final String whisperDecoder;
  final String whisperTokens;
  const ModelPaths({
    required this.vad,
    required this.speaker,
    required this.whisperEncoder,
    required this.whisperDecoder,
    required this.whisperTokens,
  });

  Map<String, String> toJson() => {
        'vad': vad,
        'speaker': speaker,
        'enc': whisperEncoder,
        'dec': whisperDecoder,
        'tok': whisperTokens,
      };

  factory ModelPaths.fromJson(Map<String, dynamic> j) => ModelPaths(
        vad: j['vad'],
        speaker: j['speaker'],
        whisperEncoder: j['enc'],
        whisperDecoder: j['dec'],
        whisperTokens: j['tok'],
      );
}

bool _initialized = false;
void _init() {
  if (!_initialized) {
    so.initBindings();
    _initialized = true;
  }
}

Float32List _normalize(Float32List v) {
  var s = 0.0;
  for (final x in v) {
    s += x * x;
  }
  final n = math.sqrt(s);
  if (n == 0) return v;
  return Float32List.fromList([for (final x in v) x / n]);
}

double _dot(Float32List a, Float32List b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    s += a[i] * b[i];
  }
  return s;
}

Float32List meanEmbedding(List<Float32List> vecs) {
  final dim = vecs.first.length;
  final m = Float32List(dim);
  for (final v in vecs) {
    for (var i = 0; i < dim; i++) {
      m[i] += v[i];
    }
  }
  return _normalize(m);
}

so.VoiceActivityDetector _vad(ModelPaths p, {double maxSpeech = 20}) => so.VoiceActivityDetector(
      config: so.VadModelConfig(
        sileroVad: so.SileroVadModelConfig(
          model: p.vad,
          threshold: 0.5,
          minSilenceDuration: 0.4,
          minSpeechDuration: 0.25,
          maxSpeechDuration: maxSpeech,
        ),
        numThreads: 1,
        debug: false,
      ),
      bufferSizeInSeconds: 60,
    );

so.SpeakerEmbeddingExtractor _extractor(ModelPaths p) => so.SpeakerEmbeddingExtractor(
      config: so.SpeakerEmbeddingExtractorConfig(model: p.speaker, numThreads: 2, debug: false),
    );

Float32List _embed(so.SpeakerEmbeddingExtractor ex, Float32List samples) {
  final s = ex.createStream();
  s.acceptWaveform(samples: samples, sampleRate: sampleRate);
  s.inputFinished();
  final e = ex.compute(s);
  s.free();
  return _normalize(e);
}

/// VAD ile sadece konuşma kısımlarını birleştirir.
Float32List _speechOnly(so.VoiceActivityDetector vad, Float32List audio) {
  const win = 512;
  final parts = <Float32List>[];
  void drain() {
    while (!vad.isEmpty()) {
      parts.add(vad.front().samples);
      vad.pop();
    }
  }

  for (var i = 0; i + win <= audio.length; i += win) {
    vad.acceptWaveform(Float32List.sublistView(audio, i, i + win));
    drain();
  }
  vad.flush();
  drain();
  vad.reset();
  final n = parts.fold<int>(0, (a, p) => a + p.length);
  final out = Float32List(n);
  var o = 0;
  for (final p in parts) {
    out.setAll(o, p);
    o += p.length;
  }
  return out;
}

class EnrollResult {
  final List<Float32List> embeddings;
  final double speechSeconds;
  EnrollResult(this.embeddings, this.speechSeconds);
}

/// Kısa cümle kayıtlarının her birinden ses parmak izi çıkarır.
EnrollResult enroll(ModelPaths p, List<String> wavPaths) {
  _init();
  final vad = _vad(p);
  final ex = _extractor(p);
  try {
    final vecs = <Float32List>[];
    var total = 0.0;
    for (final path in wavPaths) {
      final speech = _speechOnly(vad, WavReader.readAll(path));
      final secs = speech.length / sampleRate;
      if (secs < 1.0) continue;
      total += secs;
      vecs.add(_embed(ex, speech));
    }
    return EnrollResult(vecs, total);
  } finally {
    vad.free();
    ex.free();
  }
}

class KnownSpeaker {
  final String name;
  final Float32List embedding; // normalize edilmiş ortalama
  KnownSpeaker(this.name, this.embedding);
}

/// Kaydı metne çevirir ve her cümleye konuşmacı atar.
/// [progress] 0..1 arası ilerleme ve aşama adıyla çağrılır.
List<Map<String, dynamic>> transcribe(
  ModelPaths p,
  String wavPath,
  List<KnownSpeaker> speakers, {
  String language = 'tr',
  int numThreads = 4,
  void Function(double progress, String stage)? progress,
}) {
  _init();
  progress?.call(0, 'Model yükleniyor');
  final vad = _vad(p);
  final ex = _extractor(p);
  final rec = so.OfflineRecognizer(so.OfflineRecognizerConfig(
    model: so.OfflineModelConfig(
      whisper: so.OfflineWhisperModelConfig(
        encoder: p.whisperEncoder,
        decoder: p.whisperDecoder,
        language: language,
        task: 'transcribe',
        tailPaddings: 1000,
      ),
      tokens: p.whisperTokens,
      modelType: 'whisper',
      numThreads: numThreads,
      debug: false,
    ),
  ));
  final reader = WavReader.open(wavPath);

  final raw = <({double start, double end, String text, Float32List? emb})>[];
  void handle(so.SpeechSegment seg) {
    final start = seg.start / sampleRate;
    final end = start + seg.samples.length / sampleRate;
    final st = rec.createStream();
    // Türkçe sözcükler çok token'a bölünür; varsayılan sınır metni kesebiliyor
    st.setOption(key: 'max_tokens_per_second', value: '12');
    st.acceptWaveform(samples: seg.samples, sampleRate: sampleRate);
    rec.decode(st);
    final text = collapseRepeats(rec.getResult(st).text.trim());
    st.free();
    if (text.isEmpty) return;
    final emb = seg.samples.length >= minEmbedSeconds * sampleRate ? _embed(ex, seg.samples) : null;
    raw.add((start: start, end: end, text: text, emb: emb));
  }

  try {
    const win = 512;
    final total = reader.totalFrames * 16000 / reader.sampleRate;
    var done = 0;
    var carry = Float32List(0);
    progress?.call(0.01, 'Metne çevriliyor');
    while (true) {
      final chunk = reader.read(win * 64);
      if (chunk.isEmpty) break;
      final buf = Float32List(carry.length + chunk.length)
        ..setAll(0, carry)
        ..setAll(carry.length, chunk);
      var i = 0;
      for (; i + win <= buf.length; i += win) {
        vad.acceptWaveform(Float32List.sublistView(buf, i, i + win));
        while (!vad.isEmpty()) {
          handle(vad.front());
          vad.pop();
          progress?.call(0.01 + 0.97 * (done / total), 'Metne çevriliyor');
        }
      }
      carry = Float32List.fromList(Float32List.sublistView(buf, i));
      done += chunk.length;
    }
    vad.flush();
    while (!vad.isEmpty()) {
      handle(vad.front());
      vad.pop();
    }

    progress?.call(0.99, 'Konuşmacılar eşleştiriliyor');
    final labels = _assignSpeakers(raw.map((r) => r.emb).toList(), speakers);

    // Art arda aynı kişiye ait cümleleri tek balonda birleştir
    final turns = <Map<String, dynamic>>[];
    for (var i = 0; i < raw.length; i++) {
      final r = raw[i];
      final lab = labels[i];
      final last = turns.isEmpty ? null : turns.last;
      if (last != null && last['speaker'] == lab.name && r.start - (last['end'] as double) < 2.0) {
        last['end'] = r.end;
        last['text'] = '${last['text']} ${r.text}';
        if (lab.score != null) (last['_s'] as List<double>).add(lab.score!);
      } else {
        turns.add({
          'start': r.start,
          'end': r.end,
          'speaker': lab.name,
          'text': r.text,
          '_s': <double>[if (lab.score != null) lab.score!],
        });
      }
    }
    for (final t in turns) {
      final s = t.remove('_s') as List<double>;
      t['confidence'] = s.isEmpty ? null : s.reduce((a, b) => a + b) / s.length;
    }
    progress?.call(1, 'Tamamlandı');
    return turns;
  } finally {
    reader.close();
    vad.free();
    ex.free();
    rec.free();
  }
}

/// Whisper bazen aynı kelimeyi/ifadeyi döngüye girip tekrar tekrar yazar.
/// 1–4 kelimelik bir ifade art arda 2'den fazla tekrar ediyorsa tek kopyaya indirir.
String collapseRepeats(String text) {
  var w = text.split(RegExp(r'\s+'));
  for (var n = 1; n <= 4; n++) {
    final out = <String>[];
    var i = 0;
    while (i < w.length) {
      if (i + n <= w.length) {
        final gram = w.sublist(i, i + n).join(' ');
        var reps = 1;
        while (i + (reps + 1) * n <= w.length &&
            w.sublist(i + reps * n, i + (reps + 1) * n).join(' ') == gram) {
          reps++;
        }
        if (reps > 2) {
          out.addAll(w.sublist(i, i + n));
          i += reps * n;
          continue;
        }
      }
      out.add(w[i]);
      i++;
    }
    w = out;
  }
  return w.join(' ');
}

List<({String name, double? score})> _assignSpeakers(
    List<Float32List?> embs, List<KnownSpeaker> speakers) {
  final out = List<({String name, double? score})?>.filled(embs.length, null);
  // Bilinmeyenler için çevrimiçi kümeleme: her küme bir ağırlık merkezi tutar
  final centroids = <Float32List>[];
  final sums = <Float32List>[];
  for (var i = 0; i < embs.length; i++) {
    final e = embs[i];
    if (e == null) continue;
    var best = -1.0;
    KnownSpeaker? who;
    for (final s in speakers) {
      final sim = _dot(s.embedding, e);
      if (sim > best) {
        best = sim;
        who = s;
      }
    }
    if (who != null && best >= matchThreshold) {
      out[i] = (name: who.name, score: best);
      continue;
    }
    var cBest = -1.0, cIdx = -1;
    for (var c = 0; c < centroids.length; c++) {
      final sim = _dot(centroids[c], e);
      if (sim > cBest) {
        cBest = sim;
        cIdx = c;
      }
    }
    if (cIdx >= 0 && cBest >= unknownMergeThreshold) {
      for (var k = 0; k < e.length; k++) {
        sums[cIdx][k] += e[k];
      }
      centroids[cIdx] = _normalize(Float32List.fromList(sums[cIdx]));
    } else {
      centroids.add(e);
      sums.add(Float32List.fromList(e));
      cIdx = centroids.length - 1;
    }
    out[i] = (name: 'Bilinmeyen ${cIdx + 1}', score: null);
  }
  // Çok kısa cümleler: komşunun konuşmacısını al
  for (var i = 0; i < out.length; i++) {
    if (out[i] != null) continue;
    ({String name, double? score})? n;
    for (var j = i - 1; j >= 0 && n == null; j--) {
      n = out[j];
    }
    for (var j = i + 1; j < out.length && n == null; j++) {
      n = out[j];
    }
    out[i] = (name: n?.name ?? 'Bilinmeyen', score: null);
  }
  return out.cast();
}
