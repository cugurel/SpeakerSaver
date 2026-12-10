import 'package:flutter/material.dart';

const _palette = [
  Color(0xFF2F6F62),
  Color(0xFF8E4B9C),
  Color(0xFFB4572E),
  Color(0xFF3466A8),
  Color(0xFF8A7A1F),
  Color(0xFFA83A5B),
  Color(0xFF4F7A28),
  Color(0xFF5B5F97),
];

/// Her isme sabit bir renk verir (aynı kişi her ekranda aynı renkte).
Color speakerColor(String name) {
  var h = 0;
  for (final c in name.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  if (name.startsWith('Bilinmeyen')) return const Color(0xFF757575);
  return _palette[h % _palette.length];
}

class SpeakerAvatar extends StatelessWidget {
  final String name;
  final double radius;
  const SpeakerAvatar({super.key, required this.name, this.radius = 20});

  @override
  Widget build(BuildContext context) {
    final initial = name.trim().isEmpty ? '?' : name.trim().characters.first.toUpperCase();
    return CircleAvatar(
      radius: radius,
      backgroundColor: speakerColor(name),
      child: Text(initial,
          style: TextStyle(
              color: Colors.white, fontWeight: FontWeight.w600, fontSize: radius * 0.85)),
    );
  }
}

class EmptyView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  const EmptyView({super.key, required this.icon, required this.title, required this.message});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(32, 96, 32, 32),
      children: [
        Icon(icon, size: 64, color: cs.outline),
        const SizedBox(height: 16),
        Text(title,
            textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        Text(message,
            textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)),
      ],
    );
  }
}

class ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const ErrorView({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(32, 96, 32, 32),
      children: [
        Icon(Icons.cloud_off_outlined, size: 64, color: cs.error),
        const SizedBox(height: 16),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 16),
        Center(
          child: FilledButton.tonalIcon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: const Text('Tekrar dene'),
          ),
        ),
      ],
    );
  }
}

void showError(BuildContext context, Object e) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(e.toString()),
    backgroundColor: Theme.of(context).colorScheme.error,
  ));
}

Future<bool> confirm(BuildContext context, String title, String message) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Vazgeç')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Sil')),
      ],
    ),
  );
  return r ?? false;
}

/// Teknik hata metninin sadece ilk satırını (en fazla 200 karakter) gösterir.
String shortError(String? e) {
  if (e == null || e.isEmpty) return 'Bilinmeyen hata';
  final first = e.split('\n').first;
  return first.length > 200 ? '${first.substring(0, 200)}…' : first;
}
