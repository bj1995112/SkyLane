/// 出口风险检测 ipapi.is 可选 key 的密钥存储。
///
/// key 只存这里：Android 侧经 Keystore AES-GCM 加密后落
/// SharedPreferences（见 SecureKeyStore.kt），不进
/// AppSettings JSON、不进本地/WebDAV 备份、不写日志。
/// 读不到安全存储（非 Android / 通道未注册 / 解密失败）时
/// 退化为进程内存保存并由 [ExitRiskKeyStore.persistent]
/// 明示，绝不悄悄改存明文文件。
library;

import 'package:flutter/services.dart';

/// 可填 key 的源（定版只有 ipapi.is 一家可选 key；其余三家
/// 无 key）。id 与 exit_risk.dart 的 sourceId 对齐。
enum ExitRiskKeyKind { ipapi }

extension ExitRiskKeyKindInfo on ExitRiskKeyKind {
  String get storageName => switch (this) {
        ExitRiskKeyKind.ipapi => 'exit_risk_ipapi_key',
      };

  String get label => switch (this) {
        ExitRiskKeyKind.ipapi => 'ipapi.is',
      };

  /// 免费 key 注册页（设置里展示 + 可复制；应用内无浏览器
  /// 组件，不假装能一键打开）。
  String get signupUrl => switch (this) {
        ExitRiskKeyKind.ipapi => 'https://ipapi.is/app/signup',
      };

  /// 免费额度说明（2026-12-31 核对公开资料）。
  String get freeQuotaNote => switch (this) {
        ExitRiskKeyKind.ipapi => '免费账号 1000 次/天，含全部检测字段',
      };
}

abstract interface class ExitRiskKeyStore {
  /// 是否真落盘（Keystore 加密）；false = 仅本进程内存。
  bool get persistent;

  Future<String?> read(ExitRiskKeyKind kind);

  /// 保存（空字符串 = 删除）。
  Future<void> write(ExitRiskKeyKind kind, String value);
}

/// 内存实现（测试 / 安全通道不可用时的明示降级）。
class MemoryExitRiskKeyStore implements ExitRiskKeyStore {
  final Map<ExitRiskKeyKind, String> _values = <ExitRiskKeyKind, String>{};

  @override
  bool get persistent => false;

  @override
  Future<String?> read(ExitRiskKeyKind kind) async => _values[kind];

  @override
  Future<void> write(ExitRiskKeyKind kind, String value) async {
    final String v = value.trim();
    if (v.isEmpty) {
      _values.remove(kind);
    } else {
      _values[kind] = v;
    }
  }
}

/// Android Keystore 通道实现。任何通道错误都降级到内存并
/// 把 [persistent] 置 false，让设置页能明示「本次运行内
/// 保存，重启需重填」，而不是假装已安全保存。
class PlatformExitRiskKeyStore implements ExitRiskKeyStore {
  PlatformExitRiskKeyStore({MethodChannel? channel})
      : _channel =
            channel ?? const MethodChannel('com.skylane.app/secure_keys');

  final MethodChannel _channel;
  final MemoryExitRiskKeyStore _fallback = MemoryExitRiskKeyStore();
  bool _persistent = true;

  @override
  bool get persistent => _persistent;

  @override
  Future<String?> read(ExitRiskKeyKind kind) async {
    if (!_persistent) return _fallback.read(kind);
    try {
      final String? value = await _channel.invokeMethod<String>(
        'read',
        <String, Object?>{'name': kind.storageName},
      );
      final String? trimmed = value?.trim();
      return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    } on MissingPluginException {
      _persistent = false;
      return _fallback.read(kind);
    } on PlatformException {
      _persistent = false;
      return _fallback.read(kind);
    }
  }

  @override
  Future<void> write(ExitRiskKeyKind kind, String value) async {
    if (!_persistent) return _fallback.write(kind, value);
    try {
      await _channel.invokeMethod<void>('write', <String, Object?>{
        'name': kind.storageName,
        'value': value.trim(),
      });
    } on MissingPluginException {
      _persistent = false;
      await _fallback.write(kind, value);
    } on PlatformException {
      _persistent = false;
      await _fallback.write(kind, value);
    }
  }
}

/// 进程级共享实例（设置页与检测面板读同一份降级状态）。
final PlatformExitRiskKeyStore exitRiskKeyStore = PlatformExitRiskKeyStore();
