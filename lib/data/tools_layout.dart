/// Tools-page layout, chosen from the tools page header
/// palette menu and remembered. A 分组列表 is the
/// default/recommended layout (the three collapsible group
/// cards); B 页签 shows one group at a time behind equal-width
/// tabs; C 宫格 shows three group entry tiles above the
/// current group's entries. Every layout reaches the same
/// 诊断与测速 / 连接与系统 / 偏好与备份 entries exactly once.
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
