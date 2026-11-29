// 临时：迁移前后对照每条路由不看参数的可用性（不入库）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show FushiDatabase, StorageWriteGate;

class _Unreached implements Exception {
  const _Unreached();
}

class _GateRef implements WidgetRef {
  _GateRef(this.app);
  final AppModel app;
  @override
  T read<T>(ProviderListenable<T> provider) {
    if (identical(provider, appProvider)) return app as T;
    throw const _Unreached();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw const _Unreached();
}

class _GateDb implements FushiDatabase {
  @override
  final StorageWriteGate writeGate = StorageWriteGate();
  @override
  dynamic noSuchMethod(Invocation invocation) => throw const _Unreached();
}

class _GateApp implements AppModel {
  _GateApp(this.off);
  final ModuleId? off;
  @override
  final FushiDatabase database = _GateDb();
  @override
  bool get isInitialised => true;
  @override
  bool get isMigrationReadonly => false;
  @override
  bool moduleEnabled(ModuleId module) => module != off;
  @override
  ModuleVisibility get moduleVisibility => ModuleVisibility.resolve(
    prefOf: (ModuleId m) => m != off,
    isWindows: true,
    isDesktop: true,
    isIOS: false,
    isAndroid: false,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => throw const _Unreached();
}

void main() {
  test('dump', () {
    final Map<String, Object?> out = <String, Object?>{};
    void scenario(String name, ModuleId? off, bool platform) {
      gameOpsPlatformSupported = () => platform;
      final List<CtlRoute> routes = buildOpRoutes(
        OpContext(ref: _GateRef(_GateApp(off))),
      );
      for (final CtlRoute r in routes) {
        String v;
        try {
          final OpAvailability? a = r.availability?.call();
          v = a == null || a.isAvailable ? '' : '${a.code}: ${a.message}';
        } on Object {
          v = 'ERR';
        }
        if (v.isNotEmpty) {
          ((out['${r.method} ${r.pattern}'] ??= <String, Object?>{})
                  as Map<String, Object?>)[name] =
              v;
        }
      }
    }

    for (final ModuleId m in ModuleId.values) {
      scenario('off:${m.name}', m, true);
    }
    scenario('noPlatform', null, false);
    gameOpsPlatformSupported = () => Platform.isWindows;
    File(Platform.environment['FUSHI_AVAIL_DUMP']!).writeAsStringSync(
      '${const JsonEncoder.withIndent(' ').convert(<String, Object?>{for (final String k in out.keys.toList()..sort()) k: out[k]})}\n',
    );
  });
}
