// tests-for-changes: fushi/lib/src/**

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/models/store_compliance.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';

const Set<String> _kMihonFactoryMembers = <String>{
  'isSupported',
  'usesDesktopSidecar',
};

const Set<String> _kMihonFeatureSelectors = <String>{'orNull', 'required'};

const Set<String> _kLnReaderGateNames = <String>{
  'isLnReaderRuntimeSupported',
  '_lnReaderRuntimeSupported',
};

bool _endsInMihonFeature(Expression? expr) => switch (expr) {
  SimpleIdentifier(name: 'mihonFeature') => true,
  PrefixedIdentifier(identifier: SimpleIdentifier(name: 'mihonFeature')) =>
    true,
  PropertyAccess(propertyName: SimpleIdentifier(name: 'mihonFeature')) => true,
  _ => false,
};

bool _isMihonFeatureSelector(Expression? expr) => switch (expr) {
  PrefixedIdentifier(
    prefix: SimpleIdentifier(name: 'mihonFeature'),
    :final SimpleIdentifier identifier,
  ) =>
    _kMihonFeatureSelectors.contains(identifier.name),
  PropertyAccess(:final SimpleIdentifier propertyName) =>
    _kMihonFeatureSelectors.contains(propertyName.name) &&
        _endsInMihonFeature(receiverOf(expr)),
  _ => false,
};

/// 统计 [unit] 中直接引用宿主平台门的次数（注释里的同名文本不算）：
/// - `MihonRuntimeFactory.isSupported` / `MihonRuntimeFactory.usesDesktopSidecar`
/// - `mihonFeature.(orNull|required)?.hostSupported`
/// - `isLnReaderRuntimeSupported` / `_lnReaderRuntimeSupported`（含声明与引用）
int _countPlatformGateRefs(CompilationUnit unit) {
  int count = 0;
  for (final PrefixedIdentifier node in nodesOf<PrefixedIdentifier>(unit)) {
    if (node.thisOrAncestorOfType<Comment>() != null) continue;
    if (node.prefix.name == 'MihonRuntimeFactory' &&
        _kMihonFactoryMembers.contains(node.identifier.name)) {
      count++;
    }
  }
  for (final PropertyAccess node in nodesOf<PropertyAccess>(unit)) {
    if (node.thisOrAncestorOfType<Comment>() != null) continue;
    final Expression? recv = receiverOf(node);
    if (recv is SimpleIdentifier &&
        recv.name == 'MihonRuntimeFactory' &&
        _kMihonFactoryMembers.contains(node.propertyName.name)) {
      count++;
    } else if (node.propertyName.name == 'hostSupported' &&
        _isMihonFeatureSelector(recv)) {
      count++;
    }
  }
  for (final MethodInvocation node in nodesOf<MethodInvocation>(unit)) {
    if (node.thisOrAncestorOfType<Comment>() != null) continue;
    final Expression? recv = receiverOf(node);
    if (recv is SimpleIdentifier &&
        recv.name == 'MihonRuntimeFactory' &&
        _kMihonFactoryMembers.contains(node.methodName.name)) {
      count++;
    } else if (node.methodName.name == 'hostSupported' &&
        _isMihonFeatureSelector(recv)) {
      count++;
    }
  }
  for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(unit)) {
    if (id.thisOrAncestorOfType<Comment>() != null) continue;
    if (_kLnReaderGateNames.contains(id.name)) count++;
  }
  for (final FunctionDeclaration d in nodesOf<FunctionDeclaration>(unit)) {
    if (_kLnReaderGateNames.contains(d.name.lexeme)) count++;
  }
  for (final MethodDeclaration d in nodesOf<MethodDeclaration>(unit)) {
    if (_kLnReaderGateNames.contains(d.name.lexeme)) count++;
  }
  for (final VariableDeclaration d in nodesOf<VariableDeclaration>(unit)) {
    if (_kLnReaderGateNames.contains(d.name.lexeme)) count++;
  }
  return count;
}

/// 在线源「合规门 × 宿主平台门」只组合一次（[OnlineSourceKind.availability]）。
///
/// 架构重构 M3（审计 online-gate-two-axes）之前，两道门在每个消费端手工拼：视频、
/// 小说各有一个组合函数，漫画没有，漫画各入口有的只问 Mihon 平台门、有的只问合规门。
/// 只问其一的写法照样能编过，失败是静默的（iOS 上两道门碰巧都不过）。
///
/// 这条守卫钉住结构：整个 `lib/src` 里不许直接引用宿主平台门（含
/// `MihonRuntimeFactory.usesDesktopSidecar`——它与 `Platform.isAndroid` 合起来就是
/// `isSupported`，换个写法照样是只问平台），要么问 [OnlineSourceKind.isAvailable] /
/// [OnlineSourceKind.availability]，要么（只需合规、不需宿主的内容，如 mokuro.moe、
/// 网页漫画）问 [StoreRestrictedCapability]。白名单只放宿主内部自己陈述「本平台能
/// 不能造运行时 / 用哪种宿主」的地方，每处钉死引用次数，新增一处也红。
void main() {
  /// 允许直接引用平台门的文件（相对 `lib/src/`）→ 允许的引用次数与理由。平台门的
  /// 定义处 `mihon_runtime_factory.dart` 在类内不带类名引用自己，不在此列。
  const Map<String, (int, String)> allowed = <String, (int, String)>{
    'media/online/host/online_source_kind.dart': (
      3,
      '唯一组合处（含私有 LNReader 门的定义）',
    ),
    'media/manga/mihon/mihon_library_adapter.dart': (
      1,
      'Mihon 宿主适配器陈述「本平台能不能自己造运行时」（预置上下文时不适用）',
    ),
    'media/manga/mihon/mihon_manager.dart': (
      3,
      '宿主内部：桌面 sidecar 的退出关停 / 安装与卸载走 sidecar 重启的分支',
    ),
    'restricted/full/mihon_install.dart': (
      3,
      'MihonFeature 的实现：报告有没有宿主 / 装 Cloudflare 解题 / 共享运行时要不要退出关停',
    ),
  };

  test('消费端不直接引用在线源宿主平台门', () {
    final List<String> offenders = <String>[];
    final Map<String, int> counts = <String, int>{};
    for (final SourceFile file in dartSourcesUnder('lib/src')) {
      if (!mentionsAny(file.text, const <String>[
        'MihonRuntimeFactory',
        'mihonFeature',
        'isLnReaderRuntimeSupported',
        '_lnReaderRuntimeSupported',
      ])) {
        continue;
      }
      final String rel = file.path.replaceFirst('lib/src/', '');
      final int n = _countPlatformGateRefs(file.unit);
      if (n == 0) continue;
      if (allowed.containsKey(rel)) {
        counts[rel] = n;
      } else {
        offenders.add(rel);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '在线源能不能用要同时过合规门与宿主平台门，组合只写在 '
          'OnlineSourceKind.availability；消费端问 OnlineSourceKind.x.isAvailable。',
    );
    for (final MapEntry<String, (int, String)> e in allowed.entries) {
      expect(
        counts[e.key] ?? 0,
        e.value.$1,
        reason: '${e.key}：白名单里的平台门引用次数变了（${e.value.$2}）',
      );
    }
  });

  test('白名单里的文件都还存在（白名单不留死条目）', () {
    for (final String rel in allowed.keys) {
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
