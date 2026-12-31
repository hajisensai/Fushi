import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/mining/galgame_hook_code_profile.dart';
import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/op_context.dart';

/// Galgame Hook Code 配置（`luna_hook_profiles.tsv`）的控制通道路由：文本 Hook 页「导入 /
/// 导出 Hook Code」两个按钮背后的 [LunaHookCodeProfileStore.replaceFrom] /
/// [LunaHookCodeProfileStore.exportTo]，文件选择器换成路径参数（拍板台 PGpPujl99g）。
/// 只做 Windows（Galgame Hook 的平台边界，见 `docs/agent/galgame-hooking.md`）。
///
/// CLI 侧是 `fushi_cli game hook-codes / hook-codes-export / hook-codes-import`。
List<CtlRoute> buildGameHookCodeCtlRoutes(OpContext context) =>
    buildGameHookCodeCtlRoutesFor(gameHookCodeCtlDeps(context));

final Expando<GameHookCodeCtlDeps> _depsByContext =
    Expando<GameHookCodeCtlDeps>('gameHookCodeCtlDeps');

/// [context] 上的依赖（路由与 `op_descriptions_game_hook_codes.dart` 的撤销共用同一份）。
GameHookCodeCtlDeps gameHookCodeCtlDeps(OpContext context) =>
    _depsByContext[context] ??= GameHookCodeCtlDeps(
      store: LunaHookCodeProfileStore.openDefault,
      gates: context.gates,
      namesLockedGame: () => _lockedGameNames(context.appModel.database),
    );

/// 测试：给 [context] 换上假依赖（临时目录下的 store、平台判据）。
@visibleForTesting
void debugOverrideGameHookCodeCtlDeps(
  OpContext context,
  GameHookCodeCtlDeps deps,
) => _depsByContext[context] = deps;

/// [store] 当前整份内容的指纹（导入的撤销据此判断之后有没有被改过）。
Future<String> hookCodeStoreRevision(LunaHookCodeProfileStore store) =>
    store.revision();

/// 路由根。
const String kGameHookCodeCtlRoot = '/api/admin/game/hook-codes';

/// 路由依赖（测试注入临时目录下的 store）。
class GameHookCodeCtlDeps {
  const GameHookCodeCtlDeps({
    required this.store,
    required this.gates,
    this.namesLockedGame,
  });

  final Future<LunaHookCodeProfileStore> Function() store;
  final OpGates gates;

  /// 一行的标签说的是不是上锁（未解锁）游戏；null = 没有媒体锁。
  final Future<bool Function(String label)> Function()? namesLockedGame;
}

/// 标签缺省是游戏 exe 的文件名，也可以是用户写的名字：带着上锁游戏的 exe 名或名字就算。
Future<bool Function(String label)> _lockedGameNames(FushiDatabase db) async {
  final MediaVisibility visibility = await MediaVisibility.load(db);
  if (!visibility.hidesAnything) return (_) => false;
  final Set<String> names = <String>{
    for (final GalgameRow game in await db.getAllGalgames())
      if (visibility.hidesGame(game.id)) ...<String>[
        game.name.toLowerCase(),
        rootRegistry
            .localPathOrEmpty(game.exePath)
            .split(RegExp(r'[/\\]'))
            .last
            .toLowerCase(),
      ],
  }..remove('');
  return (String label) => names.any(label.toLowerCase().contains);
}

/// 路由表本体。
List<CtlRoute> buildGameHookCodeCtlRoutesFor(GameHookCodeCtlDeps deps) {
  final OpGate hook = deps.gates.galgameHook;

  String absolutePath(CtlCall call) {
    final String raw = call.requireString('path').trim();
    if (!p.isAbsolute(raw)) {
      throw CtlFailure.badRequest('path 必须是绝对路径：$raw');
    }
    return p.normalize(raw);
  }

  return <CtlRoute>[
    CtlRoute.get(kGameHookCodeCtlRoot, (CtlCall call) async {
      final LunaHookCodeProfileStore store = await deps.store();
      final List<LunaHookCodeProfile> profiles = await store.load();
      final bool Function(String label) locked =
          await deps.namesLockedGame?.call() ?? (_) => false;
      return <String, Object?>{
        'path': store.file.path,
        'profiles': <Object?>[
          for (final LunaHookCodeProfile profile in profiles)
            <String, Object?>{
              'executableSha256': profile.executableSha256,
              'module': locked(profile.moduleName)
                  ? kCtlLockedWorkTitle
                  : profile.moduleName,
              'codepage': profile.codepage,
              'hookCode': profile.hookCode,
              if (profile.label.isNotEmpty)
                'label': locked(profile.label)
                    ? kCtlLockedWorkTitle
                    : profile.label,
            },
        ],
      };
    }, availability: hook),
    CtlRoute.post('$kGameHookCodeCtlRoot/export', (CtlCall call) async {
      final LunaHookCodeProfileStore store = await deps.store();
      final String path = absolutePath(call);
      if (!Directory(p.dirname(path)).existsSync()) {
        throw CtlFailure.notFound('目录不存在：${p.dirname(path)}');
      }
      if (File(path).existsSync() && call.optBool('overwrite') != true) {
        throw CtlFailure.conflict('$path 已存在：确认覆盖后带 overwrite=true');
      }
      await store.exportTo(File(path));
      return <String, Object?>{
        'path': path,
        'profiles': (await store.load()).length,
      };
    }, availability: hook),
    CtlRoute.post('$kGameHookCodeCtlRoot/import', (CtlCall call) async {
      final LunaHookCodeProfileStore store = await deps.store();
      final String path = absolutePath(call);
      final File source = File(path);
      if (!source.existsSync()) throw CtlFailure.notFound('文件不存在：$path');
      try {
        // 与界面「导入」同一方法：整份替换（不合并），坏行整份拒绝。
        final imported = await store.importWithSnapshot(source);
        final result = <String, Object?>{
          'path': path,
          'profiles': imported.count,
          'revision': imported.revision,
        };
        // 导入前的整份配置只进撤销回执，不进回包（调用方看不到旧配置）。
        call.undoReceipt?.data['before'] = imported.before;
        return result;
      } on FormatException catch (e) {
        throw CtlFailure.rejected('不是有效的 Hook Code 配置：${e.message}');
      }
    }, availability: hook),
  ];
}
