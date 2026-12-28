import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'app/app_config.dart';
import 'app/app_shell.dart';
import 'app/app_theme.dart';
import 'app/engine_controller.dart';
import 'data/app_controller.dart';

/// SkyLane entry point. Light theme by default (warm cream); the
/// persisted theme choice wins once state is loaded.
///
/// Wiring: [AppController] (data layer) owns subscriptions / nodes /
/// settings / active profile; [EngineController] mirrors it and owns
/// strategy editing, the kernel connection, traffic and logs.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final appController = AppController();
  EngineStateStore store;
  try {
    final dir = await getApplicationSupportDirectory();
    store = FileEngineStateStore(dir.path);
  } catch (_) {
    store = MemoryEngineStateStore();
  }
  final engine = EngineController(app: appController, store: store);
  await engine.load();
  await engine.refreshKernelInfo();
  runApp(SkyLaneApp(appController: appController, engine: engine));
}

class SkyLaneApp extends StatefulWidget {
  const SkyLaneApp({
    super.key,
    required this.appController,
    required this.engine,
  });

  final AppController appController;
  final EngineController engine;

  @override
  State<SkyLaneApp> createState() => _SkyLaneAppState();
}

class _SkyLaneAppState extends State<SkyLaneApp> {
  late ThemeMode _themeMode = _modeOf(widget.appController.settings.themeMode);

  static ThemeMode _modeOf(String name) => switch (name) {
        'dark' => ThemeMode.dark,
        'system' => ThemeMode.system,
        _ => ThemeMode.light,
      };

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: _themeMode,
      home: AppShell(
        appController: widget.appController,
        engine: widget.engine,
        themeMode: _themeMode,
        onThemeModeChanged: (ThemeMode mode) {
          setState(() => _themeMode = mode);
          widget.appController.setThemeMode(mode.name);
        },
      ),
    );
  }
}
