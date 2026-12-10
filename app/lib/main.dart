import 'package:flutter/material.dart';

import 'models.dart';
import 'repo.dart';
import 'screens/people_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/transcripts_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await ModelManager.instance.load();
  await Repo.instance.load();
  Repo.instance.resume();
  runApp(const KonusmaYaziciApp());
}

class KonusmaYaziciApp extends StatefulWidget {
  const KonusmaYaziciApp({super.key});

  @override
  State<KonusmaYaziciApp> createState() => _KonusmaYaziciAppState();
}

class _KonusmaYaziciAppState extends State<KonusmaYaziciApp> {
  bool _ready = ModelManager.instance.ready;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF2F6F62);
    return MaterialApp(
      title: 'Konuşma Yazıcı',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
      darkTheme: ThemeData(
        colorSchemeSeed: seed,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: _ready
          ? const HomeShell()
          : SetupScreen(onReady: () {
              if (!_ready) setState(() => _ready = true);
              Repo.instance.resume();
            }),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  final _pages = const [TranscriptsScreen(), PeopleScreen(), SettingsScreen()];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _index, children: _pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.forum_outlined),
            selectedIcon: Icon(Icons.forum),
            label: 'Kayıtlar',
          ),
          NavigationDestination(
            icon: Icon(Icons.people_outline),
            selectedIcon: Icon(Icons.people),
            label: 'Kişiler',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Ayarlar',
          ),
        ],
      ),
    );
  }
}
