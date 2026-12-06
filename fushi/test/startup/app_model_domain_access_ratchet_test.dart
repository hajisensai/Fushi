// tests-for-changes: fushi/lib/**

/// F7 棘轮：`AppModel` 之外不再新写经 `AppModel` 直取域服务的路径。
///
/// 域服务（第一轮：偏好 / 主题 / 词典仓库 / 媒体历史 / 音频控制；第二轮起每抽出一个就加进
/// 计数：更新提醒 / 查词 / 词典维护 / 下载中心 / 发现 / 浏览器扩展 / 互联 / 弹窗词典……）有各自的 Provider
/// （`app_model.dart` 里 `appProvider` 旁的 `preferencesRepositoryProvider` 等）。`appModel.prefsRepo.x` 这类写法让调用方
/// 继续依赖 `AppModel` 类型、经 `appProvider` 才拿得到服务——是把耦合往下挪了一层。
/// 存量按文件记在 `app_model_domain_access_baseline.tsv`：某个文件的次数**多了**就红（新写了
/// 直取路径：改用 `ref.watch` / `ref.read` 对应的 Provider，或由调用方注入服务）；**少了**也红，
/// 提示把基线同步调低，让减下来的不再长回去。
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_mask.dart';

const String _kBaselinePath =
    'test/startup/app_model_domain_access_baseline.tsv';

/// 装配方（Provider 也写在这里）：它们就是持有 / 换代这些服务的地方。
const Set<String> _kExempt = <String>{'lib/src/models/app_model.dart'};

final RegExp _kAccess = RegExp(
  r'\.(?:prefsRepo|themeNotifier|dictRepo|mediaHistoryRepo|audioCtrl'
  r'|appUpdates|dictionaryLookup|dictionaryMaintenance|downloadCenter'
  r'|discoveryHost|browserExtensionHost|onlineSourcesHost|musicHost'
  r'|audiobookHost|localAudioManager|syncHost|popupDictionary)\b',
);

/// 一个文件里直取的次数（注释不算：行尾 / 块 / 文档注释一律掩成空白）。
int countDomainAccess(String source) =>
    _kAccess.allMatches(maskComments(source)).length;

Map<String, int> _actual() {
  final Map<String, int> out = <String, int>{};
  for (final FileSystemEntity e in Directory('lib').listSync(recursive: true)) {
    if (e is! File || !e.path.endsWith('.dart') || e.path.endsWith('.g.dart')) {
      continue;
    }
    final String path = e.path.replaceAll(r'\', '/');
    if (_kExempt.contains(path)) continue;
    final int n = countDomainAccess(e.readAsStringSync());
    if (n > 0) out[path] = n;
  }
  return out;
}

Map<String, int> _baseline() {
  final Map<String, int> out = <String, int>{};
  for (final String line in File(_kBaselinePath).readAsLinesSync()) {
    if (line.isEmpty || line.startsWith('#')) continue;
    final List<String> parts = line.split('\t');
    out[parts[0]] = int.parse(parts[1]);
  }
  return out;
}

void main() {
  test('经 AppModel 直取域服务的次数只减不增（按文件）', () {
    final Map<String, int> actual = _actual();
    final Map<String, int> baseline = _baseline();
    final List<String> grew = <String>[
      for (final MapEntry<String, int> e in actual.entries)
        if (e.value > (baseline[e.key] ?? 0))
          '${e.key}: ${baseline[e.key] ?? 0} -> ${e.value}',
    ];
    final List<String> shrank = <String>[
      for (final MapEntry<String, int> e in baseline.entries)
        if ((actual[e.key] ?? 0) < e.value)
          '${e.key}: ${e.value} -> ${actual[e.key] ?? 0}',
    ];
    expect(
      grew,
      isEmpty,
      reason:
          '新写了 appModel.prefsRepo / .themeNotifier / .dictRepo / '
          '.mediaHistoryRepo / .audioCtrl / .appUpdates / .dictionaryLookup / '
          '.dictionaryMaintenance / .downloadCenter / .discoveryHost / '
          '.browserExtensionHost / .onlineSourcesHost / .musicHost / '
          '.audiobookHost / .localAudioManager / .syncHost / .popupDictionary：'
          '改用 app_model.dart 里对应的 '
          'Provider（ref.watch / ref.read），或由调用方把服务本身传进来。',
    );
    expect(
      shrank,
      isEmpty,
      reason: '直取次数减少了：把 $_kBaselinePath 里这些文件的数字同步调低（删到 0 就删掉那一行）。',
    );
  });

  test('计数判据自检（变异）', () {
    expect(countDomainAccess('final x = appModel.prefsRepo.foo;'), 1);
    expect(
      countDomainAccess(
        'ref.read(appProvider).dictRepo.a(appModel.audioCtrl);',
      ),
      2,
    );
    expect(countDomainAccess('// appModel.prefsRepo 只是注释'), 0);
    expect(
      countDomainAccess('ref.watch(preferencesRepositoryProvider).foo'),
      0,
    );
    expect(countDomainAccess('final PreferencesRepository prefsRepo = r;'), 0);
    expect(countDomainAccess('appModel.dictionaryLookup.lookup(q);'), 1);
    expect(countDomainAccess('app.appUpdates.feed'), 1);
    expect(countDomainAccess('lookup(dictionaryLookup: true)'), 0);
    expect(countDomainAccess('appModel.downloadCenter.downloadSaveRoot'), 1);
    expect(countDomainAccess('ref.watch(downloadCenterProvider).x'), 0);
    expect(countDomainAccess('appModel.discoveryHost.setBtSites(s)'), 1);
    expect(countDomainAccess('ref.read(discoveryHostProvider).x'), 0);
    expect(countDomainAccess('app.browserExtensionHost.extensionApiCore'), 1);
    expect(countDomainAccess('ref.read(browserExtensionHostProvider).x'), 0);
    expect(countDomainAccess('appModel.onlineSourcesHost.mihonManager'), 1);
    expect(countDomainAccess('ref.read(onlineSourcesHostProvider).x'), 0);
    expect(countDomainAccess('appModel.musicHost.musicSession'), 1);
    expect(countDomainAccess('ref.read(musicHostProvider).x'), 0);
    expect(countDomainAccess('appModel.audiobookHost.audiobookSession'), 1);
    expect(countDomainAccess('ref.read(audiobookHostProvider).x'), 0);
    expect(countDomainAccess('appModel.localAudioManager.entries'), 1);
    expect(countDomainAccess('ref.read(localAudioProvider).entries'), 0);
    expect(countDomainAccess('appModel.syncHost.syncServerController'), 1);
    expect(countDomainAccess('ref.read(syncHostProvider).x'), 0);
    expect(countDomainAccess('final SyncHostAssembly syncHost = a;'), 0);
    expect(countDomainAccess('appModel.popupDictionary.isPopupProcess'), 1);
    expect(countDomainAccess('ref.read(popupDictionaryEntryProvider).x'), 0);
    expect(countDomainAccess('app.popupDictionaryEntry'), 0);
  });
}
