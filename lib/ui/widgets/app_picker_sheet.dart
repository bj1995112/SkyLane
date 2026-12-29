import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../platform/installed_apps.dart';
import '../pages/settings_page.dart'
    show skyIosSwitch, skyOutlineInputDecoration;

/// Bottom-sheet picker for installed Android apps, used by the
/// 流分类「安卓应用」condition. Multi-select; returns the chosen
/// package names (comma-joined by the caller into the condition
/// row), or null when cancelled.
///
/// [loader] is injectable for tests / screenshot harness; production
/// reads the real device list via [listInstalledApps].
Future<List<String>?> showAppPickerSheet(
  BuildContext context, {
  required Set<String> initiallySelected,
  Future<List<InstalledApp>> Function() loader = listInstalledApps,
}) {
  return showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.palette.sheetBackground,
    shape: const RoundedRectangleBorder(
      borderRadius:
          BorderRadius.vertical(top: Radius.circular(AppRadius.sheet)),
    ),
    builder: (BuildContext sheetContext) => _AppPickerSheet(
      initiallySelected: initiallySelected,
      loader: loader,
    ),
  );
}

class _AppPickerSheet extends StatefulWidget {
  const _AppPickerSheet({
    required this.initiallySelected,
    required this.loader,
  });

  final Set<String> initiallySelected;
  final Future<List<InstalledApp>> Function() loader;

  @override
  State<_AppPickerSheet> createState() => _AppPickerSheetState();
}

class _AppPickerSheetState extends State<_AppPickerSheet> {
  late final Set<String> _selected = <String>{...widget.initiallySelected};
  final TextEditingController _search = TextEditingController();
  String _query = '';
  bool _showSystem = false;
  List<InstalledApp>? _apps;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _apps = null;
      _error = null;
    });
    try {
      final List<InstalledApp> apps = await widget.loader();
      if (mounted) setState(() => _apps = apps);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  List<InstalledApp> get _visible {
    final List<InstalledApp> apps = _apps ?? const <InstalledApp>[];
    final String q = _query.trim().toLowerCase();
    return apps.where((InstalledApp a) {
      // Selected apps stay visible even when the system toggle is
      // off, so a pre-filled system app can be unchecked.
      if (!_showSystem && a.isSystem && !_selected.contains(a.packageName)) {
        return false;
      }
      if (q.isEmpty) return true;
      return a.name.toLowerCase().contains(q) ||
          a.packageName.toLowerCase().contains(q);
    }).toList();
  }

  bool get _queryLooksLikePackage {
    final String q = _query.trim();
    return RegExp(r'^[A-Za-z][\w]*(\.[A-Za-z][\w]*)+$').hasMatch(q) &&
        !(_apps ?? const <InstalledApp>[])
            .any((InstalledApp a) => a.packageName == q);
  }

  @override
  Widget build(BuildContext context) {
    final SkyPalette palette = context.palette;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.85,
        ),
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(context).viewInsets.bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const SizedBox(height: AppSpacing.s10),
              Center(
                child: Container(
                  width: 40,
                  height: 5,
                  decoration: BoxDecoration(
                    color: palette.borderStrong,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    AppSpacing.s18, AppSpacing.s14, AppSpacing.s18, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('选择应用', style: AppText.of(context).sectionTitle()),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      '已选 ${_selected.length} 个 · 按包名匹配，可多选',
                      style: AppText.of(context).caption(),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    TextField(
                      controller: _search,
                      onChanged: (String v) => setState(() => _query = v),
                      decoration: skyOutlineInputDecoration(
                        context,
                        hint: '搜索应用名称或包名',
                        icon: Icons.search,
                      ),
                    ),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text('显示系统应用',
                              style: AppText.of(context).bodySmall()),
                        ),
                        skyIosSwitch(
                          context,
                          value: _showSystem,
                          onChanged: (bool v) =>
                              setState(() => _showSystem = v),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Flexible(child: _body(context)),
              Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.s18,
                    AppSpacing.sm, AppSpacing.s18, AppSpacing.lg),
                child: Row(
                  children: <Widget>[
                    const Spacer(),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    FilledButton(
                      onPressed: () =>
                          Navigator.of(context).pop(_selected.toList()..sort()),
                      style: FilledButton.styleFrom(
                        backgroundColor: palette.primarySolid,
                        foregroundColor: AppColors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                        padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.s28,
                            vertical: AppSpacing.md),
                      ),
                      child: Text('确定（${_selected.length}）'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.s18, AppSpacing.xl, AppSpacing.s18, AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text('读取已安装应用失败', style: AppText.of(context).bodySmall()),
            const SizedBox(height: AppSpacing.sm),
            TextButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    if (_apps == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.s40),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final List<InstalledApp> visible = _visible;
    return ListView.builder(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.s18, AppSpacing.xs, AppSpacing.s18, AppSpacing.sm),
      itemCount: visible.length + (_queryLooksLikePackage ? 1 : 0),
      itemBuilder: (BuildContext context, int index) {
        if (index == visible.length) {
          final String pkg = _query.trim();
          final bool on = _selected.contains(pkg);
          return ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _initialTile(context, pkg),
            title:
                Text('将「$pkg」作为包名添加', style: AppText.of(context).bodySmall()),
            subtitle:
                Text('未安装或不在列表中的应用', style: AppText.of(context).caption()),
            trailing: _check(context, on),
            onTap: () =>
                setState(() => on ? _selected.remove(pkg) : _selected.add(pkg)),
          );
        }
        final InstalledApp app = visible[index];
        final bool on = _selected.contains(app.packageName);
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: app.iconPng != null
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.chip),
                  child: Image.memory(app.iconPng!,
                      width: 36, height: 36, fit: BoxFit.cover),
                )
              : _initialTile(context, app.name),
          // Name and package wrap in full: the package name is
          // the match key, ellipsizing it hides which app a
          // same-named row really is.
          title: Text(app.name, style: AppText.of(context).body()),
          subtitle: Text(
            app.isSystem ? '${app.packageName} · 系统' : app.packageName,
            style: AppText.of(context).caption(),
          ),
          trailing: _check(context, on),
          onTap: () => setState(() => on
              ? _selected.remove(app.packageName)
              : _selected.add(app.packageName)),
        );
      },
    );
  }

  Widget _initialTile(BuildContext context, String name) {
    final String initial = name.trim().isEmpty ? '?' : name.trim()[0];
    // No alignment on the Container (it would expand to the
    // tile's full width); Center with size factors keeps the
    // tile intrinsic while letting a 2x initial grow it.
    return Container(
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      padding: const EdgeInsets.all(AppSpacing.xs),
      decoration: BoxDecoration(
        color: context.palette.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.chip),
        border: Border.all(color: context.palette.border),
      ),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(initial,
            style: AppText.of(context)
                .bodySmall(context.palette.textSecondary)
                .copyWith(fontWeight: FontWeight.w700)),
      ),
    );
  }

  Widget _check(BuildContext context, bool on) {
    return Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: on ? context.palette.primarySolid : AppColors.transparent,
        border: Border.all(
          color:
              on ? context.palette.primarySolid : context.palette.borderStrong,
          width: 1.5,
        ),
      ),
      child:
          on ? const Icon(Icons.check, size: 15, color: AppColors.white) : null,
    );
  }
}
