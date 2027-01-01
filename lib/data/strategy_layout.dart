/// Strategy-page overview layout, chosen on the strategy page
/// and remembered. A 页签 is the default/recommended layout;
/// B 滚动 keeps the long overview, C 宫格 shows entry tiles.
/// Every layout reaches the same scene, traffic-flow, exit-pool,
/// rule-set, hit-analysis and unchanged rule-table functions.
enum StrategyLayout {
  tabs('A 页签', 'A Tabs'),
  scroll('B 滚动', 'B Scroll'),
  grid('C 宫格', 'C Grid');

  const StrategyLayout(this.label, this.labelEn);

  final String label;
  final String labelEn;

  static StrategyLayout fromName(Object? name) => switch (name) {
        'scroll' => StrategyLayout.scroll,
        'grid' => StrategyLayout.grid,
        _ => StrategyLayout.tabs,
      };
}
