import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/models/store_compliance.dart';

import '../helpers/source_guard.dart';

/// 在线源「合规门 × 宿主平台门」只组合一次（[OnlineSourceKind.availability]）。
///
/// 架构重构 M3（审计 online-gate-two-axes）之前，两道门在每个消费端手工拼：视频、
/// 小说各有一个组合函数，漫画没有，漫画各入口有的只问 Mihon 平台门、有的只问合规门。
/// 只问其一的写法照样能编过，失败是静默的（iOS 上两道门碰巧都不过）。
///
/// 这条守卫钉住结构：`media/`、`pages/`、`ops/`、`settings/` 里不许直接引用宿主
/// 平台门，要么问 [OnlineSourceKind.isAvailable] / [OnlineSourceKind.availability]，
/// 要么（只需合规、不需宿主的内容，如 mokuro.moe、网页漫画）问
/// [StoreRestrictedCapability]。白名单只放宿主内部自己陈述「本平台能不能造运行时」
/// 的地方。
void main() {
  /// 宿主平台门的写法。`_lnReaderRuntimeSupported` 是 [OnlineSourceKind] 的私有门，
  /// 列进来是防有人在别处再写一份同名 / 同义的 LNReader 平台门。
  final RegExp platformGate = RegExp(
    r'MihonRuntimeFactory\.isSupported|isLnReaderRuntimeSupported|'
    r'_lnReaderRuntimeSupported',
  );

  /// 允许直接引用平台门的文件（相对 `lib/src/`）。
  const Set<String> allowed = <String>{
    // 唯一组合处。
    'media/online/host/online_source_kind.dart',
    // 平台门本身。
    'media/manga/mihon/mihon_runtime_factory.dart',
    // Mihon 宿主适配器陈述「本平台能不能自己造运行时」（预置上下文时不适用）。
    'media/manga/library/online_manga_runtime_adapter.dart',
  };

  test('消费端不直接引用在线源宿主平台门', () {
    final List<String> offenders = <String>[];
    for (final String root in <String>['media', 'pages', 'ops', 'settings']) {
      final Directory dir = Directory('lib/src/$root');
      expect(dir.existsSync(), isTrue, reason: '${dir.path} 不存在');
      for (final File file in dir.listSync(recursive: true).whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        final String rel = file.path
            .replaceAll(r'\', '/')
            .replaceFirst('lib/src/', '');
        if (allowed.contains(rel)) continue;
        final String code = maskComments(file.readAsStringSync());
        if (platformGate.hasMatch(code)) offenders.add(rel);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '在线源能不能用要同时过合规门与宿主平台门，组合只写在 '
          'OnlineSourceKind.availability；消费端问 OnlineSourceKind.x.isAvailable。',
    );
  });

  test('白名单里的文件都还存在（白名单不留死条目）', () {
    for (final String rel in allowed) {
      expect(File('lib/src/$rel').existsSync(), isTrue, reason: rel);
    }
  });

  test('组合门的判据：合规不过 = storeRestricted；合规过才看宿主', () {
    for (final OnlineSourceKind kind in OnlineSourceKind.values) {
      final OnlineSourceAvailability availability = kind.availability;
      if (!kind.capability.isAvailable) {
        expect(availability, OnlineSourceAvailability.storeRestricted);
        expect(kind.isAvailable, isFalse);
        expect(kind.isDomainAvailable, isFalse);
      } else {
        expect(
          availability,
          isNot(OnlineSourceAvailability.storeRestricted),
          reason: '$kind',
        );
      }
      expect(
        kind.isAvailable,
        availability == OnlineSourceAvailability.available,
      );
    }
  });

  test('枚举名就是 ops 对外的 kind 字段值，不得改名', () {
    expect(
      OnlineSourceKind.values.map((OnlineSourceKind k) => k.name).toList(),
      <String>['novel', 'manga', 'anime'],
    );
    expect(OnlineSourceKind.novel.mihonKind, isNull);
    for (final OnlineSourceKind kind in <OnlineSourceKind>[
      OnlineSourceKind.manga,
      OnlineSourceKind.anime,
    ]) {
      expect(OnlineSourceKind.ofMihon(kind.mihonKind!), kind);
    }
    expect(
      OnlineSourceKind.anime.capability,
      StoreRestrictedCapability.onlineVideoSource,
    );
  });
}
