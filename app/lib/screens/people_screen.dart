import 'package:flutter/material.dart';

import '../repo.dart';
import '../widgets.dart';
import 'enroll_screen.dart';

class PeopleScreen extends StatefulWidget {
  const PeopleScreen({super.key});

  @override
  State<PeopleScreen> createState() => _PeopleScreenState();
}

class _PeopleScreenState extends State<PeopleScreen> {
  List<Speaker>? _items;
  String? _error;

  @override
  void initState() {
    super.initState();
    Repo.instance.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    Repo.instance.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final s = await Repo.instance.speakers();
      if (mounted) {
        setState(() {
          _items = s;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _add([Speaker? existing]) async {
    final added = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => EnrollScreen(existing: existing)),
    );
    if (added == true) _load();
  }

  Future<void> _delete(Speaker s) async {
    final ok = await confirm(context, '${s.name} silinsin mi?',
        'Bu kişinin ses örnekleri telefondan silinir. Sonraki kayıtlarda tanınmaz.');
    if (!ok) return;
    try {
      await Repo.instance.deleteSpeaker(s.id);
      _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      appBar: AppBar(title: const Text('Kişiler')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _add(),
        icon: const Icon(Icons.person_add_alt_1),
        label: const Text('Kişi tanıt'),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _error != null && items == null
            ? ErrorView(message: _error!, onRetry: _load)
            : items == null
                ? const Center(child: CircularProgressIndicator())
                : items.isEmpty
                    ? const EmptyView(
                        icon: Icons.record_voice_over_outlined,
                        title: 'Henüz kimse tanıtılmadı',
                        message: 'Konuşacak kişileri bir kez tanıtın. Her kişi '
                            'ekranda çıkan 4–6 kısa cümleyi okur. Kayıtlarda bu '
                            'kişiler otomatik olarak isimleriyle yazılır.',
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.only(bottom: 96),
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final s = items[i];
                          return ListTile(
                            leading: SpeakerAvatar(name: s.name),
                            title: Text(s.name),
                            subtitle: Text('${s.sampleCount} kayıt • '
                                '${s.sampleSeconds.toStringAsFixed(0)} sn ses'),
                            onTap: () => _add(s),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.add_circle_outline),
                                  tooltip: 'Ses örneği ekle',
                                  onPressed: () => _add(s),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline),
                                  tooltip: 'Sil',
                                  onPressed: () => _delete(s),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
      ),
    );
  }
}
