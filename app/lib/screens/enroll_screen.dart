import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../repo.dart';
import '../widgets.dart';

/// Kısa, farklı ses içeren cümleler. Yeni kişi ilk grubu, ek örnekte
/// ikinci grubu okur; böylece sesin farklı yönleri de öğrenilir.
const _sentences = [
  'Merhaba, benim adım bu uygulamaya kaydediliyor.',
  'Bugün hava çok güzel, dışarıda yürüyüş yaptım.',
  'Toplantı saat üçte başlayacak, lütfen geç kalmayın.',
  'Bir, iki, üç, dört, beş, altı, yedi, sekiz, dokuz, on.',
  'Çarşamba günü şehir dışına gitmem gerekiyor.',
  'Kahvemi şekersiz ve sütlü içmeyi severim.',
  'Geçen ayın raporunu yarın sabaha kadar hazırlarım.',
  'Ağaçların yaprakları sonbaharda sararıp düşer.',
  'Müşteriyle görüşmemiz oldukça verimli geçti.',
  'Şu dosyayı bana e-postayla gönderebilir misin?',
  'Pazartesi, salı, perşembe ve cuma ofisteyim.',
  'Öğle yemeğinde mercimek çorbası ve pilav vardı.',
];

const _perSession = 6;
const _minClips = 4;
const _minClip = Duration(milliseconds: 1500);
const _maxClip = Duration(seconds: 15);

class EnrollScreen extends StatefulWidget {
  /// Doluysa bu kişiye ek ses örneği eklenir; boşsa yeni kişi tanıtılır.
  final Speaker? existing;
  const EnrollScreen({super.key, this.existing});

  @override
  State<EnrollScreen> createState() => _EnrollScreenState();
}

class _EnrollScreenState extends State<EnrollScreen> {
  final _name = TextEditingController();
  final _rec = AudioRecorder();
  late final List<String> _texts;
  late final List<String?> _clips;
  int _current = 0;
  bool _recording = false;
  bool _busy = false;
  Duration _elapsed = Duration.zero;
  DateTime? _startedAt;
  Timer? _ticker;
  StreamSubscription<Amplitude>? _ampSub;
  double _level = 0;
  String? _pendingPath;

  bool get _isNew => widget.existing == null;
  int get _doneCount => _clips.where((c) => c != null).length;

  @override
  void initState() {
    super.initState();
    // Ek örnek eklerken öncekinden farklı cümleler seç
    final offset = _isNew
        ? 0
        : (widget.existing!.sampleCount ~/ _perSession) * _perSession % _sentences.length;
    _texts = [for (var i = 0; i < _perSession; i++) _sentences[(offset + i) % _sentences.length]];
    _clips = List.filled(_texts.length, null);
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _ampSub?.cancel();
    if (_recording) _rec.stop();
    _rec.dispose();
    for (final c in _clips) {
      if (c != null) File(c).delete().catchError((_) => File(c));
    }
    super.dispose();
  }

  void _snack(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _toggle() async => _recording ? _stop() : _start();

  Future<void> _start() async {
    if (!await _rec.hasPermission()) {
      _snack('Mikrofon izni gerekli. Ayarlardan izin verin.');
      return;
    }
    final dir = await getTemporaryDirectory();
    final path = '${dir.path}/cumle_${_current}_${DateTime.now().millisecondsSinceEpoch}.wav';
    await _rec.start(
      const RecordConfig(
        encoder: AudioEncoder.wav,
        sampleRate: 16000,
        numChannels: 1,
      ),
      path: path,
    );
    _pendingPath = path;
    _startedAt = DateTime.now();
    _ampSub = _rec.onAmplitudeChanged(const Duration(milliseconds: 100)).listen((a) {
      if (mounted) setState(() => _level = ((a.current + 60) / 60).clamp(0.0, 1.0));
    });
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final e = DateTime.now().difference(_startedAt!);
      if (e >= _maxClip) {
        _stop();
      } else if (mounted) {
        setState(() => _elapsed = e);
      }
    });
    setState(() {
      _recording = true;
      _elapsed = Duration.zero;
    });
  }

  Future<void> _stop() async {
    if (!_recording) return;
    _ticker?.cancel();
    await _ampSub?.cancel();
    final path = await _rec.stop() ?? _pendingPath;
    final dur = DateTime.now().difference(_startedAt!);
    setState(() {
      _recording = false;
      _level = 0;
    });
    if (path == null) return;
    if (dur < _minClip) {
      File(path).delete().catchError((_) => File(path));
      _snack('Çok kısa oldu. Cümlenin tamamını okuyun.');
      return;
    }
    final old = _clips[_current];
    if (old != null) File(old).delete().catchError((_) => File(old));
    setState(() {
      _clips[_current] = path;
      // Sıradaki kaydedilmemiş cümleye geç
      final next = List.generate(_texts.length, (i) => (_current + 1 + i) % _texts.length)
          .firstWhere((i) => _clips[i] == null, orElse: () => _current);
      _current = next;
    });
  }

  Future<void> _submit() async {
    final name = _name.text.trim();
    if (_isNew && name.isEmpty) {
      _snack('Lütfen bir isim girin.');
      return;
    }
    final clips = _clips.whereType<String>().toList();
    setState(() => _busy = true);
    try {
      if (_isNew) {
        await Repo.instance.addSpeaker(name, clips);
      } else {
        await Repo.instance.addSamples(widget.existing!.id, clips);
      }
      if (!mounted) return;
      _snack(_isNew ? '$name tanıtıldı' : 'Ses örnekleri eklendi');
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final recorded = _clips[_current] != null;
    final allDone = _doneCount == _texts.length;
    return Scaffold(
      appBar: AppBar(
        title: Text(_isNew ? 'Kişi tanıt' : '${widget.existing!.name} • örnek ekle'),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                children: [
                  if (_isNew) ...[
                    TextField(
                      controller: _name,
                      enabled: !_recording,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'İsim',
                        hintText: 'ör. Ayşe',
                        border: OutlineInputBorder(),
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                    ),
                    const SizedBox(height: 20),
                  ],
                  // İlerleme noktaları: dokununca o cümleye gidilir
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var i = 0; i < _texts.length; i++)
                        GestureDetector(
                          onTap: _recording ? null : () => setState(() => _current = i),
                          child: Container(
                            margin: const EdgeInsets.symmetric(horizontal: 5),
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: _clips[i] != null ? cs.primary : Colors.transparent,
                              border: Border.all(
                                color: i == _current ? cs.primary : cs.outlineVariant,
                                width: i == _current ? 2.5 : 1.5,
                              ),
                            ),
                            child: Center(
                              child: _clips[i] != null
                                  ? Icon(Icons.check, size: 18, color: cs.onPrimary)
                                  : Text('${i + 1}',
                                      style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: i == _current ? cs.primary : cs.outline)),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Text('Cümle ${_current + 1} / ${_texts.length}',
                      textAlign: TextAlign.center,
                      style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant)),
                  const SizedBox(height: 12),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
                    decoration: BoxDecoration(
                      color: _recording ? cs.errorContainer : cs.secondaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      _texts[_current],
                      textAlign: TextAlign.center,
                      style: tt.headlineSmall?.copyWith(
                        height: 1.35,
                        color: _recording ? cs.onErrorContainer : cs.onSecondaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(height: 28),
                  Center(
                    child: SizedBox(
                      width: 96,
                      height: 96,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          shape: const CircleBorder(),
                          padding: EdgeInsets.zero,
                          backgroundColor: _recording ? cs.error : cs.primary,
                        ),
                        onPressed: _busy ? null : _toggle,
                        child: Icon(_recording ? Icons.stop : Icons.mic, size: 44),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Center(
                    child: SizedBox(
                      width: 200,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: _level,
                          minHeight: 6,
                          backgroundColor: cs.surfaceContainerHighest,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _recording
                        ? 'Okuyun… ${(_elapsed.inMilliseconds / 1000).toStringAsFixed(1)} sn  •  bitince durdurun'
                        : recorded
                            ? 'Bu cümle kaydedildi. Tekrar kaydetmek için mikrofona dokunun.'
                            : 'Mikrofona dokunun, cümleyi okuyun, sonra durdurun.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!allDone && _doneCount < _minClips)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text('Kaydetmek için en az $_minClips cümle okuyun.',
                          style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
                    ),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _doneCount < _minClips || _busy || _recording ? null : _submit,
                      icon: _busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.check),
                      label: Text(_busy
                          ? 'Ses analiz ediliyor…'
                          : 'Kaydet ($_doneCount/${_texts.length})'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
