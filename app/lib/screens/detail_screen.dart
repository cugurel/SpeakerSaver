import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../repo.dart';
import '../recorder.dart';
import '../widgets.dart';

/// Bir kaydın isimli diyalog görünümü.
class DetailScreen extends StatefulWidget {
  final String id;
  const DetailScreen({super.key, required this.id});

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  Transcription? _t;
  String? _error;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final t = await Repo.instance.transcription(widget.id);
      if (!mounted) return;
      setState(() {
        _t = t;
        _error = null;
      });
      _poll?.cancel();
      if (t.isActive) _poll = Timer(const Duration(seconds: 2), _load);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  String _ts(double s) => formatDuration(Duration(seconds: s.floor()));

  String _asText(Transcription t) => [
        t.title,
        '',
        for (final s in t.segments) '[${_ts(s.start)}] ${s.speaker}: ${s.text}',
      ].join('\n');

  Future<void> _copy() async {
    final t = _t;
    if (t == null) return;
    await Clipboard.setData(ClipboardData(text: _asText(t)));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Metin panoya kopyalandı')));
    }
  }

  Future<void> _rename(String oldName) async {
    final c = TextEditingController(text: oldName.startsWith('Bilinmeyen') ? '' : oldName);
    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('"$oldName" için isim'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(hintText: 'ör. Mehmet'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Vazgeç')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Değiştir')),
        ],
      ),
    );
    if (newName == null || newName.trim().isEmpty || newName.trim() == oldName) return;
    try {
      final t = await Repo.instance.renameLabel(widget.id, oldName, newName.trim());
      if (mounted) setState(() => _t = t);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = _t;
    return Scaffold(
      appBar: AppBar(
        title: Text(t?.title ?? 'Kayıt'),
        actions: [
          if (t?.status == 'done')
            IconButton(
                onPressed: _copy, icon: const Icon(Icons.copy_all), tooltip: 'Metni kopyala'),
        ],
      ),
      body: _error != null && t == null
          ? ErrorView(message: _error!, onRetry: _load)
          : t == null
              ? const Center(child: CircularProgressIndicator())
              : switch (t.status) {
                  'done' => _dialogue(t),
                  'error' => ErrorView(
                      message: 'İşlenirken hata oluştu:\n${shortError(t.error)}',
                      onRetry: () async {
                        await Repo.instance.retry(widget.id);
                        _load();
                      }),
                  _ => _progress(t),
                },
    );
  }

  Widget _progress(Transcription t) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.graphic_eq, size: 64, color: cs.primary),
            const SizedBox(height: 20),
            Text(t.status == 'queued' ? 'Sırada bekliyor' : t.stage,
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 16),
            LinearProgressIndicator(value: t.status == 'queued' ? null : t.progress),
            const SizedBox(height: 8),
            if (t.status == 'processing') Text('%${(t.progress * 100).round()}'),
            const SizedBox(height: 16),
            Text(
              'Bu ekrandan çıkabilirsiniz; işlem telefonda devam eder. Uygulamayı kapatmayın.',
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _dialogue(Transcription t) {
    final cs = Theme.of(context).colorScheme;
    if (t.segments.isEmpty) {
      return const EmptyView(
        icon: Icons.hearing_disabled,
        title: 'Konuşma bulunamadı',
        message: 'Kayıtta anlaşılır bir konuşma tespit edilemedi.',
      );
    }
    // Konuşmacılar sırayla sola/sağa yerleşir: ilk konuşan solda.
    final order = <String>[];
    for (final s in t.segments) {
      if (!order.contains(s.speaker)) order.add(s.speaker);
    }
    return Column(
      children: [
        Material(
          color: cs.surfaceContainerLow,
          child: SizedBox(
            height: 56,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              children: [
                for (final name in order)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ActionChip(
                      avatar: SpeakerAvatar(name: name, radius: 12),
                      label: Text(name),
                      onPressed: () => _rename(name),
                      tooltip: 'İsmi değiştir',
                    ),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
            itemCount: t.segments.length,
            itemBuilder: (_, i) {
              final s = t.segments[i];
              final right = order.indexOf(s.speaker) % 2 == 1;
              return _Bubble(
                segment: s,
                right: right,
                time: _ts(s.start),
                onTapName: () => _rename(s.speaker),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _Bubble extends StatelessWidget {
  final Segment segment;
  final bool right;
  final String time;
  final VoidCallback onTapName;
  const _Bubble(
      {required this.segment, required this.right, required this.time, required this.onTapName});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = speakerColor(segment.speaker);
    final avatar = GestureDetector(
        onTap: onTapName, child: SpeakerAvatar(name: segment.speaker, radius: 16));
    final bubble = Flexible(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 8),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: Color.alphaBlend(color.withValues(alpha: 0.12), cs.surface),
          border: Border.all(color: color.withValues(alpha: 0.25)),
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(right ? 16 : 4),
            topRight: Radius.circular(right ? 4 : 16),
            bottomLeft: const Radius.circular(16),
            bottomRight: const Radius.circular(16),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  onTap: onTapName,
                  child: Text(segment.speaker,
                      style: TextStyle(fontWeight: FontWeight.w700, color: color)),
                ),
                const SizedBox(width: 8),
                Text(time, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              ],
            ),
            const SizedBox(height: 4),
            SelectableText(segment.text, style: const TextStyle(fontSize: 16, height: 1.4)),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: right ? MainAxisAlignment.end : MainAxisAlignment.start,
        children: right ? [bubble, avatar] : [avatar, bubble],
      ),
    );
  }
}
