import 'package:flutter/material.dart';

import '../models.dart';
import '../repo.dart';
import '../widgets.dart';

/// Model seçimi, indirme ve telefonda kullanılan alan.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Ayarlar')),
      body: ListenableBuilder(
        listenable: Listenable.merge([ModelManager.instance, Repo.instance]),
        builder: (context, _) {
          final mm = ModelManager.instance;
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Card(
                color: cs.primaryContainer,
                child: ListTile(
                  leading: Icon(Icons.phonelink_lock, color: cs.onPrimaryContainer),
                  title: const Text('Tamamen telefonda çalışır'),
                  subtitle: const Text(
                      'Sesler, kişiler ve metinler sadece bu telefonda saklanır. '
                      'İşlem için internet gerekmez.'),
                ),
              ),
              const SizedBox(height: 20),
              Text('Metne çevirme modeli', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              const ModelPicker(),
              const SizedBox(height: 24),
              Text('Depolama', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.sd_storage_outlined),
                title: const Text('Kayıtlar ve ses örnekleri'),
                trailing: Text(formatBytes(Repo.instance.storageBytes())),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.memory),
                title: const Text('Modeller'),
                trailing: Text(formatBytes(mm.installedBytes())),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Whisper modeli seçme/indirme kartları (ayarlar ve ilk kurulumda kullanılır).
class ModelPicker extends StatelessWidget {
  const ModelPicker({super.key});

  Future<void> _download(BuildContext context, WhisperOption o) async {
    final ok = await ModelManager.instance.download(o);
    if (ok) {
      await ModelManager.instance.select(o.id);
      Repo.instance.resume();
    } else if (context.mounted && ModelManager.instance.error != null) {
      showError(context, ModelManager.instance.error!);
    }
  }

  Future<void> _delete(BuildContext context, WhisperOption o) async {
    final ok = await confirm(context, '${o.label} silinsin mi?',
        'Model dosyaları (${formatBytes(o.bytes)}) telefondan silinir. Tekrar indirebilirsiniz.');
    if (ok) await ModelManager.instance.delete(o);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: ModelManager.instance,
      builder: (context, _) {
        final mm = ModelManager.instance;
        return Column(
          children: [
            for (final o in whisperOptions)
              Card(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: mm.whisperId == o.id ? cs.primary : cs.outlineVariant,
                    width: mm.whisperId == o.id ? 2 : 1,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(o.label,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600, fontSize: 16)),
                          ),
                          if (mm.isInstalled(o) && mm.whisperId == o.id)
                            Chip(
                              label: const Text('Kullanılıyor'),
                              avatar: Icon(Icons.check, size: 16, color: cs.primary),
                              visualDensity: VisualDensity.compact,
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text('${o.description}\nBoyut: ${formatBytes(o.bytes)}',
                          style: TextStyle(color: cs.onSurfaceVariant)),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (!mm.isInstalled(o))
                            FilledButton.tonalIcon(
                              onPressed: mm.downloading ? null : () => _download(context, o),
                              icon: const Icon(Icons.download),
                              label: const Text('İndir'),
                            )
                          else ...[
                            if (mm.whisperId != o.id)
                              FilledButton.tonal(
                                onPressed: () => mm.select(o.id),
                                child: const Text('Bunu kullan'),
                              ),
                            const Spacer(),
                            IconButton(
                              onPressed: mm.downloading ? null : () => _delete(context, o),
                              icon: const Icon(Icons.delete_outline),
                              tooltip: 'Modeli sil',
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            if (mm.downloading) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: mm.progress),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: Text('%${(mm.progress * 100).round()} • ${mm.status ?? ''}',
                        style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13)),
                  ),
                  TextButton(onPressed: mm.cancel, child: const Text('İptal')),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

/// İlk açılışta modeller yoksa gösterilen kurulum ekranı.
class SetupScreen extends StatelessWidget {
  final VoidCallback onReady;
  const SetupScreen({super.key, required this.onReady});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: ModelManager.instance,
          builder: (context, _) {
            if (ModelManager.instance.ready) {
              WidgetsBinding.instance.addPostFrameCallback((_) => onReady());
            }
            return ListView(
              padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
              children: [
                Icon(Icons.graphic_eq, size: 64, color: cs.primary),
                const SizedBox(height: 16),
                Text('Konuşma Yazıcı',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineMedium),
                const SizedBox(height: 12),
                Text(
                  'Konuşmaları telefonda, internetsiz yazıya çevirmek için '
                  'yapay zekâ modellerinin bir kez indirilmesi gerekiyor. '
                  'Wi-Fi bağlantısı önerilir.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: cs.onSurfaceVariant, height: 1.4),
                ),
                const SizedBox(height: 28),
                const ModelPicker(),
              ],
            );
          },
        ),
      ),
    );
  }
}
