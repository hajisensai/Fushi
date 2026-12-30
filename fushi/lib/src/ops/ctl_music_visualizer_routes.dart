/// music 域：歌词动画样式的用户素材包（声明在
/// `packages/fushi_cli/lib/src/ops/specs/music_visualizer_ops.dart`，BUG-5123 第三批）。
///
/// 与歌词动画面板「添加图片」同一个 [LyricVisualizerAssetStore]。面板的挑选器只给得出图片，
/// 不认的扩展名 / 超出上限的由素材库跳过；这里的调用方是命令行，先逐个核对，有一个不行就整批不做、
/// 说清是哪个，不静默丢。
///
/// 样式只认声明了素材包参数的那几个，包名只收 `[A-Za-z0-9_-]{1,40}`（素材库自己也查），两者都
/// 拼不出别处的路径。撤销只删这次复制进去、内容没变、也没被设过摆放的图。
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_assets.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_registry.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 收素材的样式目录名 → 一个包最多几张图：从各样式 / 背景声明的素材包参数派生。
Map<String, int> lyricVisualizerAssetStyles() {
  final Map<String, int> out = <String, int>{};
  for (final LyricVisualizerTuningSpec spec in <LyricVisualizerTuningSpec>[
    for (final LyricVisualizerEntry e in lyricVisualizerRegistry.values)
      ...e.tunings,
    for (final LyricVisualizerBackgroundEntry e in lyricVisualizerBackgrounds)
      ...e.tunings,
  ]) {
    if (spec is! LyricVisualizerAssetPackSpec) continue;
    out[spec.style] = math.min(out[spec.style] ?? spec.maxFiles, spec.maxFiles);
  }
  return out;
}

List<FushiOp> buildMusicVisualizerOps(OpContext context) =>
    buildMusicVisualizerOpsFor(
      store: LyricVisualizerAssetStore.open,
      gates: context.gates,
    );

/// 操作本体：依赖按回调注入（测试给临时目录）。
List<FushiOp> buildMusicVisualizerOpsFor({
  required Future<LyricVisualizerAssetStore> Function() store,
  required OpGates gates,
}) {
  final OpGate music = gates.module(ModuleId.music, kMusicModuleOffMessage);
  return <FushiOp>[
    MusicVisualizerOps.assets.bind(
      handler: (OpArgs args) async {
        final String? style = args.text(MusicVisualizerOps.listStyle);
        final String? pack = args.text(MusicVisualizerOps.listPack);
        if (pack != null) {
          if (style == null) {
            throw CtlFailure.badRequest('列一个包里的图片要同时给 style');
          }
          _requireStyle(style);
          _requirePack(pack);
          return _packJson(await store(), style, pack);
        }
        if (style != null) _requireStyle(style);
        final LyricVisualizerAssetStore assets = await store();
        return <String, Object?>{
          'styles': <Object?>[
            for (final MapEntry<String, int> e
                in lyricVisualizerAssetStyles().entries)
              if (style == null || style == e.key)
                <String, Object?>{
                  'style': e.key,
                  'maxFiles': e.value,
                  'packs': await assets.listPacks(e.key),
                },
          ],
        };
      },
      availability: music,
    ),
    MusicVisualizerOps.importImages.bind(
      handler: (OpArgs args) => _import(args, store),
      availability: music,
      availabilityFor: gates.writes,
      undo: opCustomUndo(
        ownedFields: const <String>{'images'},
        payloadOf: (CtlCall call, Map<String, Object?> _, Object? _) =>
            <String, Object?>{...call.undoReceipt!.data},
        describe: (Map<String, Object?> p) =>
            'visualizer images ${p['style']}/${p['pack']}',
        restore: ConditionalRestore(
          (Map<String, Object?> payload, Set<String> fields) =>
              _restore(store, payload, fields),
        ),
      ),
    ),
  ];
}

int _requireStyle(String style) {
  final Map<String, int> styles = lyricVisualizerAssetStyles();
  return styles[style] ??
      (throw CtlFailure.notFound(
        '没有收素材的歌词动画样式 $style（有：${styles.keys.join(' / ')}）',
      ));
}

void _requirePack(String pack) {
  if (!lyricVisualizerIsValidPackName(pack)) {
    throw CtlFailure.badRequest('素材包名只能用字母、数字、_ 和 -，最长 40 个：$pack');
  }
}

Future<Map<String, Object?>> _packJson(
  LyricVisualizerAssetStore assets,
  String style,
  String pack,
) async => <String, Object?>{
  'style': style,
  'pack': pack,
  'maxFiles': _requireStyle(style),
  'images': <Object?>[
    for (final File f in await assets.list(style, pack))
      <String, Object?>{'name': p.basename(f.path), 'bytes': await f.length()},
  ],
};

Future<Map<String, Object?>> _import(
  OpArgs args,
  Future<LyricVisualizerAssetStore> Function() store,
) async {
  final String style = args.requiredText(MusicVisualizerOps.style);
  final String pack = args.requiredText(MusicVisualizerOps.pack);
  final int maxFiles = _requireStyle(style);
  _requirePack(pack);
  final List<String> paths = args.strings(MusicVisualizerOps.paths);
  if (paths.isEmpty) {
    throw CtlFailure.badRequest('${MusicVisualizerOps.paths.name} 是空的');
  }
  for (final String path in paths) {
    if (!p.isAbsolute(path) || p.isRootRelative(path)) {
      throw CtlFailure.badRequest('图片必须是绝对路径：$path');
    }
    if (!kLyricVisualizerAssetExtensions.contains(
      p.extension(path).toLowerCase(),
    )) {
      throw CtlFailure.rejected(
        '不认的图片格式：$path（收 ${kLyricVisualizerAssetExtensions.join(' ')}）',
      );
    }
    if (!File(path).existsSync()) throw CtlFailure.notFound('没有这个文件：$path');
  }
  final LyricVisualizerAssetStore assets = await store();
  final int existing = (await assets.list(style, pack)).length;
  if (existing + paths.length > maxFiles) {
    throw CtlFailure.conflict(
      '$style 的一个素材包最多 $maxFiles 张，$pack 已有 $existing 张，放不下再加的 '
      '${paths.length} 张',
    );
  }
  final bool newPack = !assets.packDir(style, pack).existsSync();
  final List<File> added;
  final Map<String, Object?> digests = <String, Object?>{};
  try {
    added = await assets.importFiles(style, pack, paths, maxFiles: maxFiles);
    for (final File f in added) {
      digests[p.basename(f.path)] = await LyricVisualizerAssetStore.digestOf(f);
    }
  } on FileSystemException catch (e) {
    throw CtlFailure.rejected('复制图片失败：${e.message}（${e.path ?? ''}）');
  }
  if (added.length < paths.length) {
    // 查过张数之后界面也在往这个包里加（或者哪张图被移走了）：要么全部、要么都不。
    await assets.removeImported(
      style,
      pack,
      digests.cast<String, String>(),
      removeEmptyPack: newPack,
    );
    throw CtlFailure.conflict(
      '$pack 在导入期间变了，只放得下 ${added.length} 张，这次一张都没加；看一眼再试',
    );
  }
  args.undoReceipt?.data.addAll(<String, Object?>{
    'style': style,
    'pack': pack,
    'newPack': newPack,
    'files': digests,
  });
  return <String, Object?>{
    'added': <String>[...digests.keys],
    ...await _packJson(assets, style, pack),
  };
}

Future<OpUndoOutcome> _restore(
  Future<LyricVisualizerAssetStore> Function() store,
  Map<String, Object?> payload,
  Set<String> fields,
) async {
  if (payload case {
    'style': final String style,
    'pack': final String pack,
    'newPack': final bool newPack,
    'files': final Map<Object?, Object?> files,
  } when fields.contains('images')) {
    final ({List<String> removed, List<String> kept}) r = await (await store())
        .removeImported(style, pack, <String, String>{
          for (final MapEntry<Object?, Object?> e in files.entries)
            '${e.key}': '${e.value}',
        }, removeEmptyPack: newPack);
    if (r.removed.isEmpty) {
      return const OpUndoOutcome.superseded('这次导入的图片之后改过或已删，没有动');
    }
    return r.kept.isEmpty
        ? const OpUndoOutcome.done()
        : OpUndoOutcome.partial('这些图片之后改过，留着没删：${r.kept.join(', ')}');
  }
  return const OpUndoOutcome.failed('撤销载荷不完整');
}
