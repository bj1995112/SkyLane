import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/app_theme.dart';
import '../../app/engine_controller.dart';
import '../../app/l10n.dart';
import 'common_widgets.dart';

/// 日志中心 — the single place logs live in SkyLane.
///
/// Entry point is 设置 → 日志 → 日志中心. Other surfaces no longer
/// render their own log lists: the home notification bell keeps
/// only its badge count and taps through to here, and the tools /
/// insights pages carry no log card at all.
///
/// Everything is real engine state: search, category
/// （全部/内核/引擎/连接）, level and time-range filters stack;
/// aggregated repeats show ×N; copy/export act on the current
/// filter; 清除 really deletes engine-side (filtered subset when
/// a filter is active), so the badge count follows.
Future<void> showLogCenter(
  BuildContext context, {
  required EngineController engine,
  String initialLevel = '全部级别',
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: context.palette.background,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppRadius.sheet),
      ),
    ),
    builder: (BuildContext sheetContext) {
      final double maxHeight = MediaQuery.of(sheetContext).size.height * 0.88;
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const SizedBox(height: AppSpacing.sm),
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: sheetContext.palette.borderStrong,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.cardPadding,
                  AppSpacing.md,
                  AppSpacing.cardPadding,
                  0,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      sheetContext.tr('日志中心'),
                      style: AppText.of(sheetContext)
                          .pageTitle()
                          .copyWith(fontSize: AppType.metricLarge),
                    ),
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      '内核、引擎与连接事件的全部记录，只此一处',
                      style: AppText.of(sheetContext)
                          .bodySmall()
                          .copyWith(fontSize: AppType.bodyCompact),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.cardPadding,
                    AppSpacing.sm,
                    AppSpacing.cardPadding,
                    AppSpacing.xl,
                  ),
                  children: <Widget>[
                    LogCenterBody(engine: engine, initialLevel: initialLevel),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class LogCenterBody extends StatefulWidget {
  const LogCenterBody({
    super.key,
    required this.engine,
    this.initialLevel = '全部级别',
  });

  final EngineController engine;

  /// One of 全部级别 / 信息 / 警告 / 错误 / 调试. The home bell opens
  /// with 错误 when the badge is non-zero.
  final String initialLevel;

  @override
  State<LogCenterBody> createState() => _LogCenterBodyState();
}

class _LogCenterBodyState extends State<LogCenterBody> {
  final TextEditingController _searchController = TextEditingController();
  String _category = '全部';
  late String _level = widget.initialLevel;
  String _timeRange = '全部时间';
  String _query = '';
  bool _exporting = false;
  String? _exportedPath;

  /// Rows built at once; 显示更多 grows it. Keeps a 200-entry
  /// log from building every row into the sheet scroll view.
  int _displayLimit = 50;

  @override
  void initState() {
    super.initState();
    widget.engine.addListener(_onChanged);
  }

  int? _logsSignature;

  /// Engine events arrive at traffic cadence; the log list only
  /// changes when entries/counts move.
  void _onChanged() {
    final List<EngineLogEntry> logs = widget.engine.logs;
    final int signature = Object.hash(
      logs.length,
      logs.isEmpty ? null : identityHashCode(logs.last),
      logs.isEmpty ? 0 : logs.last.count,
      widget.engine.importantErrorCount,
    );
    if (signature == _logsSignature) return;
    _logsSignature = signature;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.engine.removeListener(_onChanged);
    _searchController.dispose();
    super.dispose();
  }

  bool get _filterActive =>
      _category != '全部' ||
      _level != '全部级别' ||
      _timeRange != '全部时间' ||
      _query.trim().isNotEmpty;

  bool _matches(EngineLogEntry e) {
    final bool categoryOk = switch (_category) {
      '内核' => e.isCore,
      '引擎' => !e.isCore,
      '连接' => e.isConnectionEvent,
      _ => true,
    };
    if (!categoryOk) return false;
    final bool levelOk = switch (_level) {
      '信息' => e.level == 'info',
      '警告' => e.level == 'warn',
      '错误' => e.level == 'error',
      '调试' => e.level == 'debug' || e.level == 'trace',
      _ => true,
    };
    if (!levelOk) return false;
    final DateTime now = DateTime.now();
    final DateTime? since = switch (_timeRange) {
      '近 1 小时' => now.subtract(const Duration(hours: 1)),
      '今日' => DateTime(now.year, now.month, now.day),
      '近 7 天' => DateTime(now.year, now.month, now.day)
          .subtract(const Duration(days: 6)),
      _ => null,
    };
    if (since != null && e.latestAt.isBefore(since)) return false;
    final String q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return e.message.toLowerCase().contains(q) ||
        e.level.toLowerCase().contains(q) ||
        e.categoryLabel.contains(q);
  }

  /// Newest first, current filter applied.
  List<EngineLogEntry> get _shown =>
      widget.engine.logs.reversed.where(_matches).toList();

  static String _levelLabel(String level) => switch (level) {
        'info' => '信息',
        'warn' => '警告',
        'error' => '错误',
        'debug' => '调试',
        'trace' => '跟踪',
        _ => level,
      };

  Color _levelColor(BuildContext context, EngineLogEntry e) {
    if (e.isRoutineConnectionError) return context.palette.textMuted;
    return switch (e.level) {
      'error' => context.palette.danger,
      'warn' => context.palette.warning,
      _ => context.palette.textSecondary,
    };
  }

  String _formatEntries(List<EngineLogEntry> entries) => entries
      .map(
        (EngineLogEntry e) => '${e.latestAt.toIso8601String()} [${e.level}]'
            '[${e.categoryLabel}]'
            '${e.count > 1 ? ' (×${e.count})' : ''} ${e.message}',
      )
      .join('\n');

  void _resetFilters() {
    setState(() {
      _category = '全部';
      _level = '全部级别';
      _timeRange = '全部时间';
      _query = '';
      _displayLimit = 50;
      _searchController.clear();
    });
  }

  Future<void> _confirmClear() async {
    final List<EngineLogEntry> shown = _shown;
    if (shown.isEmpty) return;
    final bool filtered = _filterActive;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(filtered ? '清除筛选出的日志？' : '清除全部日志？'),
        content: Text(
          filtered
              ? '将真正删除当前筛选出的 ${shown.length} 条日志，'
                  '其余日志保留。通知角标会随之更新，此操作不可恢复。'
              : '将真正删除全部 ${shown.length} 条日志，'
                  '通知角标一并清零，此操作不可恢复。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final int removed = filtered
        ? widget.engine.clearLogs(where: _matches)
        : widget.engine.clearLogs();
    showSkySnackBar(context, '已清除 $removed 条日志');
  }

  Future<void> _exportFile() async {
    if (_exporting) return;
    final List<EngineLogEntry> shown = _shown.reversed.toList();
    if (shown.isEmpty) return;
    setState(() => _exporting = true);
    try {
      final Directory dir = await getApplicationDocumentsDirectory();
      final DateTime now = DateTime.now();
      String two(int v) => v.toString().padLeft(2, '0');
      final String name = 'skylane-logs-'
          '${now.year}${two(now.month)}${two(now.day)}-'
          '${two(now.hour)}${two(now.minute)}${two(now.second)}.txt';
      final File file = File('${dir.path}/$name');
      final String header = 'SkyLane 日志中心\n'
          '导出时间：${now.toIso8601String()}\n'
          '范围：${_filterActive ? '当前筛选结果' : '全部日志'}'
          '（分类 $_category · 级别 $_level · 时间 $_timeRange'
          '${_query.trim().isEmpty ? '' : ' · 搜索「${_query.trim()}」'}）'
          '，共 ${shown.length} 条\n'
          '---\n';
      await file.writeAsString(
        '$header${_formatEntries(shown)}\n',
        flush: true,
      );
      await Clipboard.setData(ClipboardData(text: file.path));
      if (!mounted) return;
      setState(() => _exportedPath = file.path);
      showSkySnackBar(context, '日志文件已导出，文件路径已复制');
    } catch (e) {
      if (!mounted) return;
      showSkySnackBar(context, '导出失败：$e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// Summary chip that doubles as a filter shortcut (same
  /// control language as the segmented filters below): tapping
  /// 错误/警告/连接事件 applies that filter, 全部 resets.
  Widget _summaryChip(
    String label,
    int count,
    Color color, {
    VoidCallback? onTap,
    bool selected = false,
  }) {
    return Material(
      color: color.withValues(alpha: selected ? 0.24 : 0.12),
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.s10, vertical: AppSpacing.s5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(
              color: selected ? color : AppColors.transparent,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            '${context.tr(label)} $count',
            textAlign: TextAlign.center,
            style: AppText.of(context).bodySmall(color).copyWith(
                fontSize: AppType.labelLarge, fontWeight: FontWeight.w700),
          ),
        ),
      ),
    );
  }

  Widget _emptyState(BuildContext context) {
    final bool filteredEmpty = _filterActive && widget.engine.logs.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
      child: Column(
        children: <Widget>[
          Icon(
            Icons.terminal_outlined,
            size: 36,
            color: context.palette.textMuted,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            filteredEmpty ? '没有匹配的日志' : '暂无日志',
            style: AppText.of(context).sectionTitle().copyWith(
                fontSize: AppType.subtitle, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: AppSpacing.xxs),
          Text(
            filteredEmpty
                ? '换个关键词，或清除分类 / 级别 / 时间筛选再看'
                : '连接内核、更新规则集后，内核与引擎记录会出现在这里',
            textAlign: TextAlign.center,
            style: AppText.of(context)
                .bodySmall()
                .copyWith(fontSize: AppType.bodyCompact),
          ),
          if (filteredEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            SkyPrimaryButton(
              label: context.tr('清除筛选'),
              icon: Icons.filter_alt_off_outlined,
              onPressed: _resetFilters,
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final List<EngineLogEntry> all = widget.engine.logs;
    final List<EngineLogEntry> shown = _shown;
    final int errors = all
        .where((EngineLogEntry e) =>
            e.level == 'error' && !e.isRoutineConnectionError)
        .length;
    final int warns = all.where((EngineLogEntry e) => e.level == 'warn').length;
    final int connections =
        all.where((EngineLogEntry e) => e.isConnectionEvent).length;
    final int occurrences =
        all.fold<int>(0, (int sum, EngineLogEntry e) => sum + e.count);
    final List<EngineLogEntry> displayed = shown.take(_displayLimit).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // One horizontally scrollable row: five chips in a
        // Wrap would eat two rows of the sheet. Intrinsic
        // height (not a fixed 44px ListView) so 2x text is
        // never clipped vertically; chips keep full width.
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              _summaryChip(
                '全部',
                all.length,
                context.palette.textSecondary,
                selected: !_filterActive,
                onTap: _resetFilters,
              ),
              _summaryChip(
                '错误',
                errors,
                context.palette.danger,
                selected: _level == '错误',
                onTap: () => setState(() => _level = '错误'),
              ),
              _summaryChip(
                '警告',
                warns,
                context.palette.warning,
                selected: _level == '警告',
                onTap: () => setState(() => _level = '警告'),
              ),
              _summaryChip(
                '连接事件',
                connections,
                context.palette.success,
                selected: _category == '连接',
                onTap: () => setState(() => _category = '连接'),
              ),
              if (occurrences > all.length)
                _summaryChip('含聚合重复', occurrences, context.palette.textMuted),
            ]
                .expand((Widget chip) => <Widget>[
                      chip,
                      const SizedBox(width: AppSpacing.sm),
                    ])
                .toList(),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        TextField(
          controller: _searchController,
          autocorrect: false,
          style: AppText.of(context).body(),
          decoration: skyInputDecoration(
            context,
            label: context.tr('搜索日志'),
            hint: '关键词、域名、出口或错误内容',
            icon: Icons.search_outlined,
          ).copyWith(
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: context.tr('清除搜索'),
                    constraints:
                        const BoxConstraints(minWidth: 44, minHeight: 44),
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() {
                      _query = '';
                      _searchController.clear();
                    }),
                  ),
          ),
          onChanged: (String v) => setState(() => _query = v),
        ),
        const SizedBox(height: AppSpacing.md),
        SegmentedCapsule(
          options: const <String>['全部', '内核', '引擎', '连接'],
          selected: _category,
          onSelected: (String v) => setState(() => _category = v),
        ),
        const SizedBox(height: AppSpacing.sm),
        SegmentedCapsule(
          options: const <String>['全部级别', '信息', '警告', '错误', '调试'],
          selected: _level,
          onSelected: (String v) => setState(() => _level = v),
        ),
        const SizedBox(height: AppSpacing.sm),
        SegmentedCapsule(
          options: const <String>['全部时间', '近 1 小时', '今日', '近 7 天'],
          selected: _timeRange,
          onSelected: (String v) => setState(() => _timeRange = v),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          '显示 ${displayed.length} 条 · 筛选出 ${shown.length} 条 · '
          '共 ${all.length} 条（新→旧，点任意一条复制）'
          '${shown.length > displayed.length ? '，点下方显示更多或导出全部' : ''}',
          style: AppText.of(context)
              .bodySmall()
              .copyWith(fontSize: AppType.bodyCompact),
        ),
        const SizedBox(height: AppSpacing.sm),
        Container(
          decoration: BoxDecoration(
            color: context.palette.surface,
            borderRadius: BorderRadius.circular(AppRadius.card),
            border: Border.all(color: context.palette.border),
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.cardPadding,
            vertical: AppSpacing.xs,
          ),
          child: displayed.isEmpty
              ? _emptyState(context)
              : Column(
                  children: <Widget>[
                    for (final EngineLogEntry log in displayed)
                      InkWell(
                        onTap: () async {
                          await Clipboard.setData(
                            ClipboardData(
                                text: _formatEntries(<EngineLogEntry>[log])),
                          );
                          if (context.mounted) {
                            showSkySnackBar(context, '已复制这一条日志');
                          }
                        },
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          alignment: Alignment.centerLeft,
                          padding: const EdgeInsets.symmetric(
                              vertical: AppSpacing.xs),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '${log.latestAt.month}/${log.latestAt.day} '
                              '${log.latestAt.hour.toString().padLeft(2, '0')}:'
                              '${log.latestAt.minute.toString().padLeft(2, '0')}:'
                              '${log.latestAt.second.toString().padLeft(2, '0')} '
                              '[${_levelLabel(log.level)}·${log.categoryLabel}]'
                              '${log.count > 1 ? ' ×${log.count}' : ''} '
                              '${log.message}',
                              style: AppText.of(context).mono(
                                size: 11.5,
                                color: _levelColor(context, log),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
        if (shown.length > displayed.length) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.center,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 44),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
              ),
              onPressed: () => setState(() => _displayLimit += 100),
              icon: const Icon(Icons.expand_more, size: 18),
              label: Text(context.pick(
                '显示更多（还有 ${shown.length - displayed.length} 条）',
                'Show more (${shown.length - displayed.length} left)',
              )),
            ),
          ),
        ],
        if (_exportedPath != null) ...<Widget>[
          const SizedBox(height: AppSpacing.md),
          Text(
            '日志文件：$_exportedPath（路径已复制）',
            style: AppText.of(context).mono(
              size: 11.5,
              color: context.palette.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: <Widget>[
            Expanded(
              child: SkyPrimaryButton(
                label: context.tr(_filterActive ? '复制筛选结果' : '复制全部日志'),
                icon: Icons.copy_outlined,
                onPressed: shown.isEmpty
                    ? null
                    : () async {
                        await Clipboard.setData(
                          ClipboardData(
                            text: _formatEntries(shown.reversed.toList()),
                          ),
                        );
                        if (context.mounted) {
                          showSkySnackBar(
                            context,
                            _filterActive
                                ? '已复制 ${shown.length} 条筛选结果'
                                : '日志已复制到剪贴板',
                          );
                        }
                      },
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: shown.isEmpty || _exporting ? null : _exportFile,
                icon: _exporting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.file_download_outlined, size: 18),
                label: Text(context.tr('导出日志文件')),
                style: OutlinedButton.styleFrom(
                  foregroundColor: context.palette.textSecondary,
                  side: BorderSide(color: context.palette.borderStrong),
                  minimumSize: const Size(0, 50),
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: shown.isEmpty ? null : _confirmClear,
            icon: const Icon(Icons.delete_outline, size: 17),
            label: Text(context.tr(_filterActive ? '清除筛选出的日志' : '清除全部日志')),
            style: TextButton.styleFrom(
              foregroundColor: context.palette.danger,
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
            ),
          ),
        ),
      ],
    );
  }
}
