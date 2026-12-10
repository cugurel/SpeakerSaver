import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// 16-bit PCM WAV dosyasını parça parça okur (uzun kayıtlar belleğe sığsın diye).
/// Çok kanallı kayıtlar mono'ya indirilir; örnekleme hızı 16 kHz değilse
/// basit doğrusal yeniden örnekleme yapılır.
class WavReader {
  final RandomAccessFile _f;
  final int sampleRate;
  final int channels;
  final int dataStart;
  final int dataLength; // bayt
  int _pos = 0; // data içindeki bayt konumu

  WavReader._(this._f, this.sampleRate, this.channels, this.dataStart, this.dataLength);

  static WavReader open(String path) {
    final f = File(path).openSync();
    final fileLen = f.lengthSync();
    final head = f.readSync(12);
    if (head.length < 12 ||
        String.fromCharCodes(head.sublist(0, 4)) != 'RIFF' ||
        String.fromCharCodes(head.sublist(8, 12)) != 'WAVE') {
      f.closeSync();
      throw const FormatException('Desteklenmeyen ses dosyası (WAV olmalı)');
    }
    int? rate, ch, bits, fmt;
    var off = 12;
    while (off + 8 <= fileLen) {
      f.setPositionSync(off);
      final h = f.readSync(8);
      final id = String.fromCharCodes(h.sublist(0, 4));
      var size = ByteData.sublistView(h).getUint32(4, Endian.little);
      if (id == 'fmt ') {
        final b = ByteData.sublistView(f.readSync(16));
        fmt = b.getUint16(0, Endian.little);
        ch = b.getUint16(2, Endian.little);
        rate = b.getUint32(4, Endian.little);
        bits = b.getUint16(14, Endian.little);
      } else if (id == 'data') {
        if (fmt != 1 && fmt != 0xFFFE || bits != 16) {
          f.closeSync();
          throw const FormatException('Sadece 16-bit PCM WAV destekleniyor');
        }
        // Kayıt düzgün kapanmadıysa boyut alanı hatalı olabilir: dosya sonuna kadar oku
        final avail = fileLen - (off + 8);
        if (size == 0 || size == 0xFFFFFFFF || size > avail) size = avail;
        return WavReader._(f, rate!, ch!, off + 8, size);
      }
      off += 8 + size + (size & 1);
    }
    f.closeSync();
    throw const FormatException('WAV dosyasında ses verisi bulunamadı');
  }

  int get totalFrames => dataLength ~/ (2 * channels);
  double get durationSeconds => totalFrames / sampleRate;

  /// En fazla [frames] kare okur ve 16 kHz mono float örnekler döndürür.
  /// Dosya bittiğinde boş liste döner.
  Float32List read(int frames) {
    final remaining = dataLength - _pos;
    final want = math.min(remaining, frames * 2 * channels);
    if (want <= 0) return Float32List(0);
    _f.setPositionSync(dataStart + _pos);
    final bytes = _f.readSync(want);
    _pos += bytes.length;
    final bd = ByteData.sublistView(bytes);
    final n = bytes.length ~/ (2 * channels);
    final mono = Float32List(n);
    for (var i = 0; i < n; i++) {
      var s = 0;
      for (var c = 0; c < channels; c++) {
        s += bd.getInt16((i * channels + c) * 2, Endian.little);
      }
      mono[i] = s / (32768.0 * channels);
    }
    return sampleRate == 16000 ? mono : _resample(mono, sampleRate, 16000);
  }

  void close() => _f.closeSync();

  /// Tüm dosyayı 16 kHz mono olarak okur (kısa kayıtlar için).
  static Float32List readAll(String path) {
    final r = WavReader.open(path);
    try {
      return r.read(r.totalFrames);
    } finally {
      r.close();
    }
  }
}

Float32List _resample(Float32List x, int from, int to) {
  final n = (x.length * to / from).floor();
  final y = Float32List(n);
  final ratio = from / to;
  for (var i = 0; i < n; i++) {
    final p = i * ratio;
    final j = p.floor();
    final t = p - j;
    final a = x[j];
    final b = j + 1 < x.length ? x[j + 1] : a;
    y[i] = a + (b - a) * t;
  }
  return y;
}
