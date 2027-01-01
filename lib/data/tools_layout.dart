/// Tools-page layout, chosen from the tools page header
/// palette menu and remembered. A 分组列表 is the
/// default/recommended layout (the three collapsible group
/// cards); B 页签 shows one group at a time behind equal-width
/// tabs; C 宫格 shows three group entry tiles above the
/// current group's entries. Every layout reaches the same
/// group entries exactly once.
enum ToolsLayout {
  grouped('A 分组列表', 'A Grouped list'),
  tabs('B 页签', 'B Tabs'),
  grid('C 宫格', 'C Grid');

  const ToolsLayout(this.label, this.labelEn);

  final String label;
  final String labelEn;

  static ToolsLayout fromName(Object? name) => switch (name) {
        'tabs' => ToolsLayout.tabs,
        'grid' => ToolsLayout.grid,
        _ => ToolsLayout.grouped,
      };
}

/// One tools-page group card （分组卡）: identity + header copy.
///
/// This registry is the single source of truth for the tools
/// card-style category: the tools page builds its group shells
/// from it, the card-style editor lists one 单独设置 entry per
/// registered group, the fold menu and the persisted
/// expanded-group whitelist derive from it, and the 一键推荐
/// 工具主题范围 summary counts overrides over it. Adding a
/// future tools group therefore takes one entry here plus its
/// entry rows on the tools page — the new group automatically
/// joins the 工具 card-style scope, gets its own slot
/// (`tools.<key>`), editor entry, fold toggle and recommended
/// registration, with no other wiring. New entry rows inside
/// an existing group need nothing at all: they render inside
/// that group's shell and inherit its style.
class ToolsCardGroup {
  const ToolsCardGroup({
    required this.key,
    required this.title,
    required this.titleEn,
    required this.shortTitle,
  });

  /// Stable id: persisted expanded state and the card-style
  /// slot (`tools.<key>`) both key off it; never rename.
  final String key;
  final String title;
  final String titleEn;

  /// Tab label （页签布局）.
  final String shortTitle;

  /// Card-style slot for this group alone, under the 工具
  /// scope: slot > 工具 scope > global.
  String get slotId => ToolsCardGroups.slotId(key);

  /// Fold-menu label, e.g. 诊断与测速折叠.
  String get foldLabel => '$title折叠';
}

/// Every tools group card, in page order.
abstract final class ToolsCardGroups {
  static const ToolsCardGroup diag = ToolsCardGroup(
    key: 'diag',
    title: '诊断与测速',
    titleEn: 'Diagnostics & speed test',
    shortTitle: '诊断',
  );
  static const ToolsCardGroup system = ToolsCardGroup(
    key: 'system',
    title: '连接与系统',
    titleEn: 'Connection & system',
    shortTitle: '系统',
  );
  static const ToolsCardGroup prefs = ToolsCardGroup(
    key: 'prefs',
    title: '应用与数据',
    titleEn: 'App & data',
    shortTitle: '数据',
  );

  static const List<ToolsCardGroup> all = <ToolsCardGroup>[diag, system, prefs];

  static List<String> get keys =>
      <String>[for (final ToolsCardGroup g in all) g.key];

  static String slotId(String key) => 'tools.$key';
}
