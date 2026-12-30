/// Enabled-state honesty: a disabled policy must never look like
/// a condition that "does not match". The simulator shadow-judges
/// disabled policies, saving-and-enabling works from the class
/// editor path, and re-enabling a shadowed per-app policy heals
/// its position.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';
import 'package:skylane/core/compiler.dart';
import 'package:skylane/core/match_simulator.dart';
import 'package:skylane/core/models.dart';
import 'package:skylane/core/presets.dart';

ProxyNode _node(String id) => ProxyNode(
      id: id,
      name: id,
      protocol: ProxyProtocol.vless,
      server: '$id.example.com',
      port: 443,
      uuid: 'bf000d23-0752-40b4-affe-68f7707a9661',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('simulator shadow-judges a disabled per-app policy', () async {
    final RoutingProfile base = recommendedProfile();
    final FlowPolicy appPolicy = FlowPolicy(
      id: 'pol-app',
      name: '我的应用',
      flowClass: FlowClass(
        id: 'class-app',
        name: '我的应用',
        packageNames: const <String>['com.example.app'],
      ),
      poolId: base.pools.first.id,
      enabled: false,
    );
    final RoutingProfile profile = base.copyWith(
      policies: <FlowPolicy>[...base.policies, appPolicy],
    );
    final Map<String, dynamic> config =
        compileConfig(profile, <ProxyNode>[_node('n1')]);
    final SimOutcome outcome = await simulateCompiledConfig(
      config,
      profile,
      const SimInput(
        domain: 'www.example.com',
        port: 443,
        network: 'tcp',
        packageName: 'com.example.app',
      ),
    );
    expect(outcome.disabledShadows.map((s) => s.policyId),
        contains('pol-app'));
    expect(outcome.explain().join('\n'), contains('本可命中'));
    expect(outcome.explain().join('\n'), contains('已停用'));
  });

  test('re-enabling a shadowed per-app policy heals its position',
      () {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    engine.setNodes(<ProxyNode>[_node('n1')]);
    final RoutingProfile base = recommendedProfile();
    final FlowPolicy appPolicy = FlowPolicy(
      id: 'pol-app',
      name: '我的应用',
      flowClass: FlowClass(
        id: 'class-app',
        name: '我的应用',
        packageNames: const <String>['com.example.app'],
      ),
      poolId: base.pools.first.id,
      enabled: false,
    );
    engine.setProfile(base.copyWith(
      policies: <FlowPolicy>[...base.policies, appPolicy],
    ));
    final bool moved = engine.setPolicyEnabled('pol-app', true);
    expect(moved, isTrue);
    final List<FlowPolicy> policies = engine.profile.policies;
    final int appIndex = policies.indexWhere((p) => p.id == 'pol-app');
    final int cnIndex = policies.indexWhere((p) => p.id == 'policy-cn');
    expect(appIndex, lessThan(cnIndex));
    expect(policies[appIndex].enabled, isTrue);
  });

  test('updateFlowClass save-and-enable enables and heals', () {
    final EngineController engine =
        EngineController(store: MemoryEngineStateStore());
    engine.setNodes(<ProxyNode>[_node('n1')]);
    final RoutingProfile base = recommendedProfile();
    final FlowPolicy appPolicy = FlowPolicy(
      id: 'pol-app',
      name: '我的应用',
      flowClass: FlowClass(
        id: 'class-app',
        name: '我的应用',
        packageNames: const <String>['com.example.app'],
      ),
      poolId: base.pools.first.id,
      enabled: false,
    );
    engine.setProfile(base.copyWith(
      policies: <FlowPolicy>[...base.policies, appPolicy],
    ));
    // Plain save keeps it disabled.
    engine.updateFlowClass('pol-app',
        flowClass: appPolicy.flowClass.copyWith(name: '改名应用'));
    expect(
        engine.profile.policies
            .firstWhere((p) => p.id == 'pol-app')
            .enabled,
        isFalse);
    // Save-and-enable turns it on ahead of CN-direct.
    engine.updateFlowClass(
      'pol-app',
      flowClass: appPolicy.flowClass,
      enablePolicy: true,
    );
    final List<FlowPolicy> policies = engine.profile.policies;
    final int appIndex = policies.indexWhere((p) => p.id == 'pol-app');
    final int cnIndex = policies.indexWhere((p) => p.id == 'policy-cn');
    expect(policies[appIndex].enabled, isTrue);
    expect(appIndex, lessThan(cnIndex));
  });
}
