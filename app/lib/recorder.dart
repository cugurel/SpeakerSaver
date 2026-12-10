import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

String formatDuration(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  final mm = m.toString().padLeft(2, '0'), ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

enum RecState { idle, recording, paused, finished }

/// Kayıt düğmeleri, süre ve ses seviyesi göstergesi.
/// Kayıt bitince [onFinished] dosya yolu ve süre ile çağrılır.
class RecorderPanel extends StatefulWidget {
  final void Function(String path, Duration duration) onFinished;
  final VoidCallback? onReset;
  final Duration? minDuration;
  final String filePrefix;

  const RecorderPanel({
    super.key,
    required this.onFinished,
    this.onReset,
    this.minDuration,
    this.filePrefix = 'kayit',
  });

  @override
  State<RecorderPanel> createState() => _RecorderPanelState();
}

class _RecorderPanelState extends State<RecorderPanel> {
  final _rec = AudioRecorder();
  RecState _state = RecState.idle;
  Duration _elapsed = Duration.zero;
  Timer? _timer;
  StreamSubscription<Amplitude>? _ampSub;
  double _level = 0; // 0..1
  String? _path;

  @override
  void dispose() {
    _timer?.cancel();
    _ampSub?.cancel();
    if (_state == RecState.recording || _state == RecState.paused) {
      _rec.stop();
    }
    _rec.dispose();
    super.dispose();
  }

  void _snack(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _start() async {
    if (!await _rec.hasPermission()) {
      _snack('Mikrofon izni gerekli. Ayarlardan izin verin.');
      return;
    }
    final dir = await getTemporaryDirectory();
    final path =
        '${dir.path}/${widget.filePrefix}_${DateTime.now().millisecondsSinceEpoch}.wav';
    await _rec.start(
      const RecordConfig(
        encoder: AudioEncoder.wav,
        sampleRate: 16000,
        numChannels: 1,
      ),
      path: path,
    );
    _path = path;
    _ampSub = _rec.onAmplitudeChanged(const Duration(milliseconds: 120)).listen((a) {
      // dBFS (-60..0) -> 0..1
      final v = ((a.current + 60) / 60).clamp(0.0, 1.0);
      if (mounted) setState(() => _level = v);
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_state == RecState.recording) setState(() => _elapsed += const Duration(seconds: 1));
    });
    setState(() {
      _state = RecState.recording;
      _elapsed = Duration.zero;
    });
  }

  Future<void> _pauseResume() async {
    if (_state == RecState.recording) {
      await _rec.pause();
      setState(() {
        _state = RecState.paused;
        _level = 0;
      });
    } else {
      await _rec.resume();
      setState(() => _state = RecState.recording);
    }
  }

  Future<void> _stop() async {
    final min = widget.minDuration;
    if (min != null && _elapsed < min) {
      _snack('En az ${min.inSeconds} saniye kaydedin.');
      return;
    }
    final path = await _rec.stop() ?? _path;
    _timer?.cancel();
    await _ampSub?.cancel();
    setState(() {
      _state = RecState.finished;
      _level = 0;
    });
    if (path != null) widget.onFinished(path, _elapsed);
  }

  Future<void> _reset() async {
    if (_path != null) {
      try {
        await File(_path!).delete();
      } catch (_) {}
    }
    setState(() {
      _state = RecState.idle;
      _elapsed = Duration.zero;
      _path = null;
    });
    widget.onReset?.call();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final active = _state == RecState.recording || _state == RecState.paused;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          formatDuration(_elapsed),
          style: Theme.of(context).textTheme.displayMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
                fontWeight: FontWeight.w300,
              ),
        ),
        const SizedBox(height: 8),
        Text(
          switch (_state) {
            RecState.idle => 'Kayda başlamak için dokunun',
            RecState.recording => 'Kaydediliyor…',
            RecState.paused => 'Duraklatıldı',
            RecState.finished => 'Kayıt hazır',
          },
          style: TextStyle(color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: 220,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: _level,
              minHeight: 6,
              backgroundColor: cs.surfaceContainerHighest,
            ),
          ),
        ),
        const SizedBox(height: 28),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (active)
              IconButton.filledTonal(
                iconSize: 32,
                onPressed: _pauseResume,
                icon: Icon(_state == RecState.paused ? Icons.play_arrow : Icons.pause),
                tooltip: _state == RecState.paused ? 'Devam et' : 'Duraklat',
              ),
            if (active) const SizedBox(width: 24),
            if (_state == RecState.finished)
              OutlinedButton.icon(
                onPressed: _reset,
                icon: const Icon(Icons.refresh),
                label: const Text('Yeniden kaydet'),
              )
            else
              SizedBox(
                width: 84,
                height: 84,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    shape: const CircleBorder(),
                    backgroundColor: active ? cs.error : cs.primary,
                    padding: EdgeInsets.zero,
                  ),
                  onPressed: active ? _stop : _start,
                  child: Icon(active ? Icons.stop : Icons.mic, size: 40),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
