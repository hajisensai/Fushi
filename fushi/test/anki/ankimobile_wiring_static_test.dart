import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

void main() {
  test('iOS platform services use the AnkiMobile repository', () {
    final src = File(
      'lib/src/platform/platform_services.dart',
    ).readAsStringSync();

    expect(
      src,
      contains("import 'package:fushi/src/anki/ankimobile_repository.dart';"),
    );
    expect(src, contains('if (Platform.isIOS)'));
    expect(src, contains('createAnkiRepository: AnkiMobileRepository.new'));
  });

  test('Riverpod Anki repository is created from PlatformServices', () {
    final src = File('lib/src/anki/anki_view_model.dart').readAsStringSync();

    expect(
      src,
      contains("import 'package:fushi/src/platform/platform_providers.dart';"),
    );
    expect(src, contains('ref.watch(platformServicesProvider)'));
    expect(
      src,
      isNot(contains('if (isAndroidPlatform) return AnkiRepository();')),
    );
  });

  // AnkiMobile/iOS 是 BaseAnkiRepository 之外**另一份**「渲染前重建 context」的落卡路径。
  // packages/fushi_anki 里那条同名守卫只读包内 lib/src/base_anki_repository.dart，
  // 结构上照不到 fushi/ 下这一份——手抄逐字段重建在这里漏一个新字段（本次是
  // clipStartMs/clipEndMs），iOS 用户的卡就少一块，而全套测试仍绿。
  test('AnkiMobile 渲染路径用 withMediaRefs 而非手抄重建 AnkiMiningContext', () {
    final String src = File(
      'lib/src/anki/ankimobile_repository.dart',
    ).readAsStringSync();
    final String body = methodBody(src, '_renderMinedFieldsForAnkiMobile({');
    // 自检：截出来的必须真是方法体，否则下面那条 isFalse 又变成空转。
    expect(
      body.contains('context.withMediaRefs('),
      isTrue,
      reason: 'AnkiMobile 渲染路径必须经 withMediaRefs 带全字段（锚点漂移也会红）',
    );
    expect(
      body.contains('AnkiMiningContext('),
      isFalse,
      reason: '又在 _renderMinedFieldsForAnkiMobile 里手抄 context 了——新字段迟早再漏',
    );
  });
}
