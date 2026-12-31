import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path_provider/path_provider.dart';

import 'app/app_config.dart';
import 'app/app_shell.dart';
import 'app/app_theme.dart';
import 'app/engine_controller.dart';
import 'app/l10n.dart';
import 'data/app_controller.dart';
import 'data/app_store.dart' show AppSettings;
import 'ui/widgets/card_system.dart';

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

class _SkyLaneAppState extends State<SkyLaneApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    // 语言=跟随系统时，系统语言变化立即生效。
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild on settings changes so a language switch applies
    // immediately (and persists via AppController.setLanguage).
    return ListenableBuilder(
      listenable: widget.appController,
      builder: (BuildContext context, Widget? _) {
        // Resolve `system` against the current platform locale;
        // didChangeLocales rebuilds when the system language flips.
        final String language =
            SkyLanguage.resolve(widget.appController.settings.language);
        // Theme selection applies immediately: AppController
        // notifies on setTheme, and this builder re-reads settings.
        final SkyThemeId themeId = SkyThemeId.parse(
          widget.appController.settings.themeId,
          legacyMode: widget.appController.settings.themeMode,
        );
        final Color customSeed =
            Color(widget.appController.settings.customThemeSeed);
        final bool followSystem = themeId == SkyThemeId.system;
        return MaterialApp(
          title: AppConfig.appName,
          debugShowCheckedModeBanner: false,
          theme: followSystem
              ? AppTheme.light()
              : AppTheme.of(themeId, customSeed: customSeed),
          darkTheme: followSystem
              ? AppTheme.dark()
              : AppTheme.of(themeId, customSeed: customSeed),
          themeMode: followSystem
              ? ThemeMode.system
              : (themeId.brightness == Brightness.dark
                  ? ThemeMode.dark
                  : ThemeMode.light),
          locale: SkyLanguage.localeOf(language),
          supportedLocales: SkyLanguage.supportedLocales,
          localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          builder: (BuildContext context, Widget? child) => SkyL10n(
            language: language,
            // Card-style truth for every page/sheet: persisted
            // config + saved-style library from AppSettings,
            // edits debounce-persist back through updateSettings.
            child: CardStyleScopeProvider(
              config: widget.appController.settings.cardStyleConfig,
              library: widget.appController.settings.cardPresetLibrary,
              onPersist: (CardStyleConfig config, CardPresetLibrary library) {
                widget.appController.updateSettings((AppSettings s) {
                  s.cardStyleConfig = config;
                  s.cardPresetLibrary = library;
                });
              },
              child: child ?? const SizedBox.shrink(),
            ),
          ),
          home: AppShell(
            appController: widget.appController,
            engine: widget.engine,
          ),
        );
      },
    );
  }
}
