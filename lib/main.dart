import 'package:flutter/material.dart';

import 'app/app_config.dart';
import 'app/app_shell.dart';
import 'app/app_theme.dart';

/// SkyLane entry point. Light theme by default (warm cream, matching
/// the reference direction); dark theme is one tap away in settings.
/// The shell owns module navigation and shared UI state.
void main() {
  runApp(const SkyLaneApp());
}

class SkyLaneApp extends StatefulWidget {
  const SkyLaneApp({super.key});

  @override
  State<SkyLaneApp> createState() => _SkyLaneAppState();
}

class _SkyLaneAppState extends State<SkyLaneApp> {
  ThemeMode _themeMode = ThemeMode.light;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      themeMode: _themeMode,
      home: AppShell(
        themeMode: _themeMode,
        onThemeModeChanged: (ThemeMode mode) {
          setState(() => _themeMode = mode);
        },
      ),
    );
  }
}
