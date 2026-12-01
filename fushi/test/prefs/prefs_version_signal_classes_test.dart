import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preference_keys.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/aggregate_sync_service.dart';

/// 架构重构 F5 第一步在 app 登记表上的落点：写偏好抬不抬跨进程水位 `prefs_version` 按
/// 键类别（`PrefKeyRegistry.signalsOtherProcesses`）。别的进程（`:popup`、悬浮词典、
/// 第二块屏面板）只靠这个水位决定要不要整表重载偏好缓存，所以：
/// * 它们从**自己的缓存**读的状态键必须声明成跨进程状态（漏了 = 弹窗拿着过期值）；
/// * 高频写的状态键必须声明成状态（漏了 = 每写一次别的进程整表重读，F5 想消掉的代价）。
void main() {
  bool signals(String key) => kFushiPrefRegistry.signalsOtherProcesses(key);

  test('弹窗类宿主从自己的偏好缓存读的状态键：写入抬水位', () {
    for (final String key in <String>[
      // 主进程发布给 `:popup` 镜像的作品会话。
      kWorkProfileSessionPrefKey,
      // `srsMiningTarget` / `moduleEnabled(ModuleId.srs)` 的判定标记：新装时主进程
      // 只写这一把键，不抬水位的话先起来的热弹窗一直按判定前读。
      PreferencesRepository.srsMiningTargetInstallDefaultKey,
      // AI 多 key 轮换的冷却记录：弹窗查词的 AI 请求从自己的缓存挑 key。
      PreferencesRepository.aiKeyHealthPrefKey,
      // `:popup` 启动时也跑远程查词开关迁移，从缓存读这个标记。
      PreferencesRepository.remoteLookupHostSwitchesMigratedKey,
    ]) {
      expect(signals(key), isTrue, reason: key);
    }
  });

  test('播放进度 / 带戳状态：写入不抬水位', () {
    for (final String key in <String>[
      'audiobook_pos_book',
      'audiobook_pos_at_book',
      'video_remote_position_host/item',
      'video_remote_position_at_host/item',
      'video_duration_ms_host/item',
      'tts_resume_book',
    ]) {
      expect(signals(key), isFalse, reason: key);
    }
  });

  test('每个按通道分槽的基名 × 全部通道：已登记且写入不抬水位', () {
    for (final String base in SyncRepository.perChannelPrefBases) {
      for (final SyncChannelScope scope in SyncChannelScope.all) {
        final String key = scope.key(base);
        expect(kFushiPrefRegistry.isDeclared(key), isTrue, reason: key);
        expect(signals(key), isFalse, reason: key);
      }
    }
  });

  test('源码里每一处 SyncChannelScope.key(<基名>) 都在按通道基名清单里', () {
    final Set<String> bases = _perChannelBasesUsedInSource();
    // 非空 = 扫描确实扫到了（防目录或正则失效后零命中假绿）。
    expect(bases, contains('sync_aggregate_last_pushed_hash'));
    expect(
      bases.difference(SyncRepository.perChannelPrefBases.toSet()),
      isEmpty,
      reason:
          '新增的按通道偏好键要在 SyncRepository.prefKeyDefs 登记（类别、策略与真实编码）'
          '并计入 perChannelPrefBases',
    );
  });

  test('聚合快照上次上传哈希：登记的编码与引擎实际读写（getPrefTyped<String>）一致', () {
    for (final SyncChannelScope scope in SyncChannelScope.all) {
      final String key = scope.key(kAggregateLastPushedHashPrefBase);
      final PrefKeyDef? def = kFushiPrefRegistry.lookup(key);
      expect(def, isA<PrefKey<String>>(), reason: key);
      final PrefKey<String> typed = def! as PrefKey<String>;
      // 引擎经 setPrefTyped<String> 写 = PrefCodec.encode；登记表按同一编码读回。
      expect(typed.encode('h1'), PrefCodec.encode('h1'), reason: key);
      expect(typed.decode(PrefCodec.encode('h1')), 'h1', reason: key);
      expect(typed.decode(null), '', reason: key);
    }
  });

  test('用户设置与未登记的键：写入抬水位', () {
    expect(signals('nobody_registered_me'), isTrue);
    expect(signals(kDesktopCloseToTrayPref.name), isTrue);
  });

  test('版本键自己登记为状态（写库入口另外排除它，不在自己的值上再抬）', () {
    expect(signals(PreferencesRepository.prefsVersionKey), isFalse);
  });
}

/// 扫描 app 与引擎源码里 `<…scope…>.key(<基名>)`、`SyncChannelScope.xxx(…).key(<基名>)`
/// 的每一处调用，把基名解析成字符串（字面量直接取；标识符按源码里的
/// `<名字> = '<值>';` 常量声明解析）。解析不出来的调用点必须在 [_kNotPrefBaseCallSites]
/// 里写明理由，否则直接失败——不让「换了个写法」悄悄漏出扫描。
Set<String> _perChannelBasesUsedInSource() {
  final Map<String, String> sources = <String, String>{
    for (final String dir in <String>['lib', '../packages/fushi_engine/lib'])
      for (final File f
          in Directory(dir)
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart')))
        f.path: f.readAsStringSync(),
  };
  final RegExp constDecl = RegExp(r"\b(\w+)\s*=\s*'([^'$]+)'\s*;");
  final Map<String, String> consts = <String, String>{
    for (final String src in sources.values)
      for (final RegExpMatch m in constDecl.allMatches(src)) m[1]!: m[2]!,
  };
  // 接收者是名字里带 scope 的标识符（`scope.key(`、`channelScope.key(`），或
  // `SyncChannelScope.forBackendType(…)` 换行后接 `.key(`。
  final RegExp call = RegExp(
    r'(?:\b\w*[sS]cope|SyncChannelScope\.\w+\([^;]*?\))\s*\.key\(\s*([^)]*?)\s*\)',
  );
  final Set<String> bases = <String>{};
  final List<String> unresolved = <String>[];
  sources.forEach((String path, String src) {
    if (!src.contains('ChannelScope')) return;
    final String file = File(path).uri.pathSegments.last;
    // 注释里提到的 `scope.key(...)` 不是调用点。
    final String code = src.replaceAll(
      RegExp(r'^\s*//.*$', multiLine: true),
      '',
    );
    for (final RegExpMatch m in call.allMatches(code)) {
      final String arg = m[1]!;
      final String site = '$file:$arg';
      if (_kNotPrefBaseCallSites.contains(site)) continue;
      final String? base = arg.startsWith("'") && arg.endsWith("'")
          ? arg.substring(1, arg.length - 1)
          : consts[arg.split('.').last];
      if (base == null) {
        unresolved.add(site);
      } else {
        bases.add(base);
      }
    }
  });
  expect(unresolved, isEmpty, reason: '解析不出基名的 scope.key(...) 调用点');
  return bases;
}

/// 不是「偏好键基名」的 `scope.key(...)` 调用点（`<文件名>:<实参>`）及理由。
const Set<String> _kNotPrefBaseCallSites = <String>{
  // `sync_baselines` 表的进度基线维度名，不是偏好键（`progressBaselineDimensionOf`）。
  "sync_manager.dart:'progress'",
  // 登记表自身按基名清单展开的循环变量。
  'sync_repository.dart:base',
};
