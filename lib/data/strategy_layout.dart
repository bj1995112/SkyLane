/// Strategy-page overview layout, chosen on the strategy page
/// and remembered. 页签 is the default/recommended layout;
/// 一页滚动 keeps the long overview with sub-pages for pools,
/// rule sets and diagnostics. Both layouts reach the same
/// scene, traffic-flow, exit-pool, rule-set, hit-analysis and
/// unchanged rule-table functions. The retired grid layout's
/// stored value ('grid') migrates to 页签 on load.
enum StrategyLayout {
  tabs('页签', 'Tabs'),
  scroll('一页滚动', 'One-page scroll');

  const StrategyLayout(this.label, this.labelEn);

  final String label;
  final String labelEn;

  static StrategyLayout fromName(Object? name) => switch (name) {
        'scroll' => StrategyLayout.scroll,
        // 'tabs', the retired 'grid' and anything unknown all
        // land on the default 页签 layout.
        _ => StrategyLayout.tabs,
      };
}
