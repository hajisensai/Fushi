/// 本机汉字笔顺库（拍板台 MrB2IVwbj_）：原生笔顺格与模板卡面（经卡面虚拟域）都从这里取
/// KanjiVG 数据。数据怎么下、落在哪见 `kanji_stroke_data_asset.dart`。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/model_assets/app_model_assets.dart';
import 'package:fushi/src/srs/kanji_stroke_data_asset.dart';
import 'package:fushi/src/srs/kanji_strokes.dart';

/// 本机笔顺库（全应用单例 [kanjiStrokeLibrary]）。数据就绪状态变化（装好 / 被删）时通知。
class KanjiStrokeLibrary extends ChangeNotifier {
  KanjiStrokeLibrary({
    Future<String> Function()? rootResolver,
    ModelAssetManager? assets,
    HttpClient Function()? clientFactory,
  }) : _rootResolver =
           rootResolver ??
           (() async => (await kanjiStrokeRootDirectory()).path),
       _assets = assets ?? modelAssets,
       _clientFactory = clientFactory {
    _assets.addListener(_onAssets);
  }

  final Future<String> Function() _rootResolver;
  final ModelAssetManager _assets;
  final HttpClient Function()? _clientFactory;

  /// 解析结果缓存（按字，最近用过的在后）。
  static const int _cacheLimit = 256;
  final LinkedHashMap<String, KanjiStrokes?> _cache =
      LinkedHashMap<String, KanjiStrokes?>();

  String? _root;
  bool? _ready;

  Future<String> _rootPath() async => _root ??= await _rootResolver();

  /// 数据是否就绪（首次调用读盘，之后用记下的结果；装好 / 删除时刷新）。
  Future<bool> isReady() async =>
      _ready ??= await kanjiStrokeDataReady(await _rootPath());

  /// 最近一次已知的就绪状态（还没查过时 null）。
  bool? get readyHint => _ready;

  /// 正在下载。
  bool get installing => _assets.isInstalling(kKanjiStrokeAssetId);

  /// 下载进度（没在下时 null）。
  ModelAssetProgress? get progress => _assets.progressOf(kKanjiStrokeAssetId);

  /// 最近一次下载失败的原因。
  String? get lastError => _assets.lastErrorOf(kKanjiStrokeAssetId);

  bool _wasInstalling = false;

  /// 下载开始 / 结束都转发成本库的通知；一次下载结束（成功 / 失败 / 取消，不论是谁发起、
  /// 发起方还在不在听）就重读就绪标记——卡面不必等设置页的订阅跑完。
  void _onAssets() {
    final bool now = installing;
    if (_wasInstalling && !now) {
      unawaited(_refreshReady());
    }
    if (_wasInstalling != now) {
      _wasInstalling = now;
      notifyListeners();
    } else if (now) {
      notifyListeners();
    }
  }

  Future<void> _refreshReady() async =>
      _setReady(await kanjiStrokeDataReady(await _rootPath()));

  /// 确保数据就绪：没装时起一次下载（已在下就挂上去）。返回的流随进度更新，装好正常结束，
  /// 失败以原错误结束。**取消订阅不停下载**（要停用 [cancel]）。
  Stream<ModelAssetProgress> ensure() async* {
    final String root = await _rootPath();
    yield* _assets.ensure(
      KanjiStrokeDataAsset(root: root, clientFactory: _clientFactory),
    );
    await _refreshReady();
  }

  /// 卡面要用时按需起下载：已就绪 / 正在下 / 本次运行已失败过（原因在 [lastError]，由设置页
  /// 重试）时什么都不做。
  void ensureInBackground() {
    if (_ready ?? false) return;
    if (installing || lastError != null) return;
    unawaited(
      ensure().drain<void>().catchError((Object _) {
        // 失败原因由管理器记在 lastError；设置页展示并提供重试。
      }),
    );
  }

  /// 停止下载。
  Future<void> cancel() => _assets.cancel(kKanjiStrokeAssetId);

  /// 删除本机数据。
  Future<void> delete() async {
    final Directory root = Directory(await _rootPath());
    if (await root.exists()) await root.delete(recursive: true);
    _cache.clear();
    _setReady(false);
  }

  bool _disposed = false;

  void _setReady(bool ready) {
    // 下载结束后的就绪重读可能晚于 dispose（测试里换库、热重启）：丢掉。
    if (_disposed || _ready == ready) return;
    _ready = ready;
    if (!ready) _cache.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _assets.removeListener(_onAssets);
    super.dispose();
  }

  /// [char] 的 KanjiVG 原文；数据未就绪或没有这个字时 null。
  Future<Uint8List?> svgBytes(String char) async {
    if (!await isReady()) return null;
    final File file = File(
      p.join(kanjiStrokeSvgDirOf(await _rootPath()), kanjiVgFileName(char)),
    );
    try {
      return await file.readAsBytes();
    } on FileSystemException {
      // 文件没了：可能整份数据被存储页删了，重读一次标记。
      _setReady(await kanjiStrokeDataReady(await _rootPath()));
      return null;
    }
  }

  /// [char] 的笔顺；数据未就绪或 KanjiVG 没有这个字时 null。
  Future<KanjiStrokes?> strokesFor(String char) async {
    if (_cache.containsKey(char)) {
      final KanjiStrokes? hit = _cache.remove(char);
      _cache[char] = hit;
      return hit;
    }
    final Uint8List? bytes = await svgBytes(char);
    if (bytes == null && !(_ready ?? false)) return null;
    final KanjiStrokes? parsed = bytes == null
        ? null
        : parseKanjiVgSvg(char, utf8.decode(bytes, allowMalformed: true));
    _cache[char] = parsed;
    if (_cache.length > _cacheLimit) _cache.remove(_cache.keys.first);
    return parsed;
  }
}

/// 查字桥仅向页面交付已解析的几何数据，不返回原始 SVG 或字典脚本。
Future<Map<String, Object?>?> popupKanjiStrokes(
  Object? request, {
  KanjiStrokeLibrary? library,
}) async {
  if (request is! Map<Object?, Object?> || request['character'] is! String) {
    return null;
  }
  final String char = request['character'] as String;
  if (char.runes.length != 1 || kanjiStrokeChars(char).isEmpty) return null;
  final KanjiStrokes? data = await (library ?? kanjiStrokeLibrary).strokesFor(
    char,
  );
  if (data == null || data.paths.isEmpty) return null;
  return <String, Object?>{
    'paths': data.paths,
    'size': kKanjiVgCanvas,
    'numbers': <List<num>>[
      for (final KanjiStrokeNumber n in data.numbers) <num>[n.x, n.y, n.number],
    ],
  };
}

/// 全应用唯一的笔顺库。
final KanjiStrokeLibrary kanjiStrokeLibrary = KanjiStrokeLibrary();

/// 卡面 / 设置页取笔顺库的入口（测试里换成假库）。
final Provider<KanjiStrokeLibrary> kanjiStrokeLibraryProvider =
    Provider<KanjiStrokeLibrary>((Ref ref) => kanjiStrokeLibrary);
