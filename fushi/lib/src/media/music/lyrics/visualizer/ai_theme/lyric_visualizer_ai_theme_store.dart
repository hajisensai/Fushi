/// AI 歌词动画主题的每首缓存（[AiFeature.musicVisualizerTheme]）。
///
/// 一首一个 JSON 文件（`<支持目录>/music_visualizer_ai_themes/<sha1(trackUid)>.json`）：
/// 重开同一首直接复用，不再花一次请求。AI 产物，按 `fushi/CLAUDE.md` §13 设备本地——这个目录
/// 不在备份 / 同步 / Profile 的收集范围里（备份只收数据库与登记过的媒体目录）。
///
/// 可撤销（§13「AI 的写操作必须可回滚」）：记录里除了当前主题还留着**上一版**（可能是「没有
/// 主题 = 封面取色」）。生成 / 改回封面取色都把当前那份挪进上一版；撤销就两者互换，所以撤销
/// 本身也能再撤销。两者都空时删文件。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:flutter/foundation.dart' show immutable;
import 'package:path/path.dart' as p;

import 'package:fushi/src/ai/ai_music_visualizer_theme_assistant.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 一首的缓存记录。
@immutable
class LyricVisualizerAiThemeRecord {
  const LyricVisualizerAiThemeRecord({
    this.current,
    this.previous,
    this.hasPrevious = false,
    this.updatedAtMs = 0,
  });

  /// 正在用的主题；null = 封面取色（用户改回过，或从没生成过）。
  final AiMusicVisualizerTheme? current;

  /// 上一版（[hasPrevious] 为真时有意义；null = 上一版是封面取色）。
  final AiMusicVisualizerTheme? previous;
  final bool hasPrevious;
  final int updatedAtMs;

  static const LyricVisualizerAiThemeRecord empty =
      LyricVisualizerAiThemeRecord();

  /// 什么都没有（不必落盘）。
  bool get isEmpty => current == null && previous == null;

  /// 换上 [next]，当前那份进上一版。
  LyricVisualizerAiThemeRecord replacedWith(
    AiMusicVisualizerTheme? next, {
    required int nowMs,
  }) => LyricVisualizerAiThemeRecord(
    current: next,
    previous: current,
    hasPrevious: true,
    updatedAtMs: nowMs,
  );

  /// 与 [other] 是同一份主题（不看写入时刻）。按落盘内容比：颜色存成 8 位十六进制，内存里算出来的
  /// 那份带小数，直接比会误判成不同。
  bool sameThemes(LyricVisualizerAiThemeRecord other) =>
      hasPrevious == other.hasPrevious &&
      sameCurrent(other) &&
      _encoded(previous) == _encoded(other.previous);

  /// 内容指纹（不看写入时刻）：外部 AI 读取时拿到，写回时在 [LyricVisualizerAiThemeStore.change]
  /// 里核对。连上一版一起算：换过又换回来，能撤销到的那份已经不同了。
  String get revision => sha1
      .convert(
        utf8.encode(
          isEmpty
              ? ''
              : '$hasPrevious ${_encoded(current)} ${_encoded(previous)}',
        ),
      )
      .toString()
      .substring(0, 16);

  /// 正在用的主题与 [other] 的一样。
  bool sameCurrent(LyricVisualizerAiThemeRecord other) =>
      _encoded(current) == _encoded(other.current);

  static String _encoded(AiMusicVisualizerTheme? theme) =>
      jsonEncode(theme?.toJson());

  /// 撤销：当前与上一版互换（没有上一版原样返回）。
  LyricVisualizerAiThemeRecord reverted({required int nowMs}) => hasPrevious
      ? LyricVisualizerAiThemeRecord(
          current: previous,
          previous: current,
          hasPrevious: true,
          updatedAtMs: nowMs,
        )
      : this;

  Map<String, Object?> toJson() => <String, Object?>{
    'v': 1,
    'current': current?.toJson(),
    'previous': previous?.toJson(),
    'hasPrevious': hasPrevious,
    'updatedAt': updatedAtMs,
  };

  /// 坏文件 / 未知版本当空记录（缓存而已，丢了顶多再生成一次）。
  static LyricVisualizerAiThemeRecord fromJson(Object? json) {
    if (json is! Map || json['v'] != 1) return empty;
    final AiMusicVisualizerTheme? current = AiMusicVisualizerTheme.fromJson(
      json['current'],
    );
    final AiMusicVisualizerTheme? previous = AiMusicVisualizerTheme.fromJson(
      json['previous'],
    );
    final Object? at = json['updatedAt'];
    return LyricVisualizerAiThemeRecord(
      current: current,
      previous: previous,
      hasPrevious: json['hasPrevious'] == true,
      updatedAtMs: at is int ? at : 0,
    );
  }
}

/// 文件存取。目录可注入（测试用临时目录）；app 里大家共用 [instance]。
///
/// 改主题一律走 [change]：歌词动画的控制器与外部 AI 的写回共用它，读改写排队做，写完经 [changes]
/// 通知正在显示的那首换上。
class LyricVisualizerAiThemeStore {
  LyricVisualizerAiThemeStore({Future<Directory> Function()? directory})
    : _directory = directory ?? _defaultDirectory;

  static final LyricVisualizerAiThemeStore instance =
      LyricVisualizerAiThemeStore();

  final Future<Directory> Function() _directory;

  static Future<Directory> _defaultDirectory() async => Directory(
    AppStorageArea.musicVisualizerAiThemes.pathUnder(
      (await AppPaths.supportRootDirectory()).path,
    ),
  );

  /// 文件名不含曲目 uid 原文（uid 里可能有路径 / URL 字符）。
  static String fileNameFor(String trackUid) =>
      '${sha1.convert(utf8.encode(trackUid))}.json';

  Future<File> _fileFor(String trackUid) async =>
      File(p.join((await _directory()).path, fileNameFor(trackUid)));

  Future<LyricVisualizerAiThemeRecord> load(String trackUid) async {
    if (trackUid.isEmpty) return LyricVisualizerAiThemeRecord.empty;
    final File f = await _fileFor(trackUid);
    try {
      if (!await f.exists()) return LyricVisualizerAiThemeRecord.empty;
      return LyricVisualizerAiThemeRecord.fromJson(
        jsonDecode(await f.readAsString()),
      );
    } on FormatException {
      return LyricVisualizerAiThemeRecord.empty;
    } on FileSystemException {
      return LyricVisualizerAiThemeRecord.empty;
    }
  }

  final StreamController<({String trackUid, LyricVisualizerAiThemeRecord now})>
  _changes =
      StreamController<
        ({String trackUid, LyricVisualizerAiThemeRecord now})
      >.broadcast();

  /// 经 [change] 写下的每一次改动。
  Stream<({String trackUid, LyricVisualizerAiThemeRecord now})> get changes =>
      _changes.stream;

  Future<void> _tail = Future<void>.value();

  /// 在现有记录上改一次：[next] 返回新记录，原样返回同一个对象 = 不改。返回改前与改后。
  Future<
    ({LyricVisualizerAiThemeRecord before, LyricVisualizerAiThemeRecord after})
  >
  change(
    String trackUid,
    LyricVisualizerAiThemeRecord Function(LyricVisualizerAiThemeRecord current)
    next,
  ) {
    final Future<
      ({
        LyricVisualizerAiThemeRecord before,
        LyricVisualizerAiThemeRecord after,
      })
    >
    result = _tail.then((_) async {
      final LyricVisualizerAiThemeRecord before = await load(trackUid);
      final LyricVisualizerAiThemeRecord after = next(before);
      if (!identical(before, after)) {
        await save(trackUid, after);
        _changes.add((trackUid: trackUid, now: after));
      }
      return (before: before, after: after);
    });
    // 排队只看先后：这次失败由它自己的调用方处理，不带累后面的。
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// 写入（空记录删文件）。先写临时文件再改名，写到一半退出不留坏文件。
  Future<void> save(
    String trackUid,
    LyricVisualizerAiThemeRecord record,
  ) async {
    if (trackUid.isEmpty) return;
    final File f = await _fileFor(trackUid);
    if (record.isEmpty) {
      if (await f.exists()) await f.delete();
      return;
    }
    await f.parent.create(recursive: true);
    final File tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(record.toJson()), flush: true);
    await tmp.rename(f.path);
  }
}
