/// Kernel version display label: every surface shows the
/// `sing-box` prefix so the core number is not mistaken for
/// the SkyLane app version.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:skylane/app/engine_controller.dart';

void main() {
  group('formatKernelVersionLabel', () {
    test('adds sing-box prefix to the bare libbox version', () {
      expect(
        EngineController.formatKernelVersionLabel('1.15.0-beta.6'),
        'sing-box 1.15.0-beta.6',
      );
    });

    test('keeps a leading v', () {
      expect(
        EngineController.formatKernelVersionLabel('v1.15.0'),
        'sing-box v1.15.0',
      );
    });

    test('does not double the prefix', () {
      expect(
        EngineController.formatKernelVersionLabel('sing-box 1.15.0'),
        'sing-box 1.15.0',
      );
      expect(
        EngineController.formatKernelVersionLabel('Sing-Box 1.15.0'),
        'Sing-Box 1.15.0',
      );
    });

    test('trims whitespace', () {
      expect(
        EngineController.formatKernelVersionLabel(' 1.15.0 '),
        'sing-box 1.15.0',
      );
    });
  });
}
