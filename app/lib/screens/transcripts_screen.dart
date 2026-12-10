import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../repo.dart';
import '../recorder.dart';
import '../widgets.dart';
import 'detail_screen.dart';

String formatDate(DateTime d) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:${two(d.minute)}';
}

class TranscriptsScreen extends StatefulWidget {
  const TranscriptsScreen({super.key});

  @override
  State<TranscriptsScreen> createState() => _TranscriptsScreenState();
}

class _TranscriptsScreenState extends State<TranscriptsScreen> {
  List<Transcription>? _items;
  String? _error;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    Repo.instance.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    Repo.instance.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final t = await Repo.instance.transcriptions();
      if (!mounted) return;
      setState(() {
        _items = t;
        _error = null;
      });
      // İşlenen kayıt varsa ilerlemeyi takip et
      _poll?.cancel();
      if (t.any((e) => e.isActive)) {
        _poll = Timer(const Duration(seconds: 3), _load);
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _open(String id) async {
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => DetailScreen(id: id)));
    _load();
  }

  Future<void> _newRecording() async {
    final id = await Navigator.of(context)
        .push<String>(MaterialPageRoute(builder: (_) => const RecordScreen()));
    await _load();
    if (id != null) _open(id);
  }

  Future<void> _pickFile() async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['wav']);
    if (files.isEmpty || files.first.path == null) return;
    final f = files.first;
    if (!mounted) return;
    final title = f.name.replaceAll(RegExp(r'\.[^.]+$'), '');
    try {
      final t = await runWithProgress(context, 'Ekleniyor…',
          () => Repo.instance.upload(f.path!, title));
      await _load();
      _open(t.id);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _delete(Transcription t) async {
    final ok = await confirm(context, 'Kayıt silinsin mi?',
        '"${t.title}" ve metni telefondan kalıcı olarak silinir.');
    if (!ok) return;
    try {
      await Repo.instance.deleteTranscription(t.id);
      _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Kayıtlar'),
        actions: [
          IconButton(
            onPressed: _pickFile,
            icon: const Icon(Icons.upload_file),
            tooltip: 'WAV ses dosyası ekle',
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newRecording,
        icon: const Icon(Icons.mic),
        label: const Text('Yeni kayıt'),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _error != null && items == null
            ? ErrorView(message: _error!, onRetry: _load)
            : items == null
                ? const Center(child: CircularProgressIndicator())
                : items.isEmpty
                    ? const EmptyView(
                        icon: Icons.forum_outlined,
                        title: 'Henüz kayıt yok',
                        message: 'Önce "Kişiler" sekmesinden konuşacak kişileri '
                            'tanıtın, sonra "Yeni kayıt" ile konuşmayı kaydedin. '
                            'Hazır bir ses dosyasını yukarıdaki düğmeyle yükleyebilirsiniz.',
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.only(bottom: 96),
                        itemCount: items.length,
                        itemBuilder: (_, i) => _tile(items[i]),
                      ),
      ),
    );
  }

  Widget _tile(Transcription t) {
    final cs = Theme.of(context).colorScheme;
    Widget subtitle;
    Widget leading;
    switch (t.status) {
      case 'done':
        leading = CircleAvatar(
            backgroundColor: cs.primaryContainer,
            child: Icon(Icons.forum, color: cs.onPrimaryContainer));
        final dur = t.duration != null
            ? formatDuration(Duration(seconds: t.duration!.round()))
            : '';
        subtitle = Text('${formatDate(t.createdAt)} • $dur'
            '${t.speakers.isNotEmpty ? '\n${t.speakers.join(', ')}' : ''}');
      case 'error':
        leading = CircleAvatar(
            backgroundColor: cs.errorContainer,
            child: Icon(Icons.error_outline, color: cs.onErrorContainer));
        subtitle = Text('Hata: ${shortError(t.error)}',
            maxLines: 2, overflow: TextOverflow.ellipsis);
      default:
        leading = CircleAvatar(
          backgroundColor: cs.surfaceContainerHighest,
          child: const SizedBox(
              width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
        );
        subtitle = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.status == 'queued' ? 'Sırada bekliyor' : '${t.stage} • %${(t.progress * 100).round()}'),
            const SizedBox(height: 6),
            LinearProgressIndicator(value: t.status == 'queued' ? null : t.progress),
          ],
        );
    }
    return ListTile(
      leading: leading,
      title: Text(t.title),
      subtitle: subtitle,
      isThreeLine: t.status == 'done' && t.speakers.isNotEmpty,
      onTap: () => _open(t.id),
      onLongPress: () => _delete(t),
    );
  }
}

Future<T> runWithProgress<T>(
    BuildContext context, String label, Future<T> Function() task) async {
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(children: [
          const CircularProgressIndicator(),
          const SizedBox(width: 20),
          Expanded(child: Text(label)),
        ]),
      ),
    ),
  );
  try {
    return await task();
  } finally {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
  }
}

/// Konuşmayı kaydedip telefonda metne çeviren ekran.
class RecordScreen extends StatefulWidget {
  const RecordScreen({super.key});

  @override
  State<RecordScreen> createState() => _RecordScreenState();
}

class _RecordScreenState extends State<RecordScreen> {
  final _title = TextEditingController();
  String? _path;
  List<Speaker>? _speakers;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    Repo.instance.speakers().then((s) {
      if (mounted) setState(() => _speakers = s);
    }).catchError((_) {});
  }

  Future<void> _send() async {
    if (_path == null) return;
    setState(() => _busy = true);
    try {
      final t = await Repo.instance.upload(_path!, _title.text);
      if (mounted) Navigator.of(context).pop(t.id);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sp = _speakers;
    return Scaffold(
      appBar: AppBar(title: const Text('Yeni kayıt')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          TextField(
            controller: _title,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Başlık (isteğe bağlı)',
              hintText: 'ör. Haftalık toplantı',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          if (sp != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: sp.isEmpty
                    ? Row(children: [
                        Icon(Icons.info_outline, color: cs.tertiary),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text('Tanıtılmış kişi yok. Konuşmacılar '
                              '"Bilinmeyen 1, 2…" olarak yazılır; isimleri sonradan verebilirsiniz.'),
                        ),
                      ])
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Tanınacak kişiler',
                              style: TextStyle(color: cs.onSurfaceVariant)),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final s in sp)
                                Chip(
                                  avatar: SpeakerAvatar(name: s.name, radius: 12),
                                  label: Text(s.name),
                                ),
                            ],
                          ),
                        ],
                      ),
              ),
            ),
          const SizedBox(height: 40),
          RecorderPanel(
            filePrefix: 'konusma',
            onFinished: (p, _) => setState(() => _path = p),
            onReset: () => setState(() => _path = null),
          ),
          const SizedBox(height: 40),
          FilledButton.icon(
            onPressed: _path == null || _busy ? null : _send,
            icon: _busy
                ? const SizedBox(
                    width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.send),
            label: Text(_busy ? 'Ekleniyor…' : 'Metne çevir'),
          ),
        ],
      ),
    );
  }
}
