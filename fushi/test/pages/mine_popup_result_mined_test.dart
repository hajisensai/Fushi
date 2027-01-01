import 'package:flutter_test/flutter_test.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/mine_failure_notice.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show MinePopupResult;
import 'package:fushi_anki/fushi_anki.dart';

import '../helpers/dart_decl_ast.dart';

/// [MinePopupResult.mined]：「收下了」的两种结局给弹窗的信号必须不同。
///
/// 进了待发制卡队列的卡此刻不在 Anki 里：若按成功返回 `ankiConnect:true`，popup.js 会
/// 回查 Anki 查重、查不到就把按钮翻回「+」，诱导用户再制一张。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('进了待发队列 → queued：画 ✓、不回查 Anki、没有 note id', () {
    final MinePopupResult r = MinePopupResult.mined(const MineOutcome.queued());
    expect(r.queued, isTrue);
    expect(r.ankiConnect, isFalse);
    expect(r.note?.noteId, isNull);
  });

  test('真的进了 Anki → ankiConnect 带回 note id', () {
    final MinePopupResult r = MinePopupResult.mined(
      const MineOutcome.success(
        note: AnkiNoteHandle(collection: 'test', noteId: 42),
      ),
    );
    expect(r.queued, isFalse);
    expect(r.ankiConnect, isTrue);
    expect(r.note?.noteId, 42);
  });

  // 内容交给宿主之后弹窗可能已经关了：没成又没说原因的结果，没有任何人会提示，卡就悄悄没了。
  test('没被收下的每一种都说得清：带原因、宿主说过了、或用户自己放弃', () {
    LocaleSettings.setLocale(AppLocale.en);
    final Map<String, Object?> error = MinePopupResult.error(
      'disk full',
    ).toJson();
    expect(error['message'], contains('disk full'));
    expect(MinePopupResult.error().toJson()['message'], t.card_export_failed);
    expect(MineFailureNotice.isReportableFailure(error), isTrue);

    final Map<String, Object?> told = const MinePopupResult.told(
      duplicate: true,
    ).toJson();
    expect(told[MineFailureNotice.hostReportedKey], isTrue);
    expect(told['duplicate'], isTrue);
    expect(told, isNot(contains('message')));
    expect(MineFailureNotice.isReportableFailure(told), isFalse);

    for (final MinePopupResult r in <MinePopupResult>[
      MinePopupResult.error(),
      const MinePopupResult.told(),
      const MinePopupResult.cancelled(),
    ]) {
      expect(r.accepted, isFalse);
    }
  });

  test('没有能造出「空结果」的构造', () {
    final ClassDeclaration type =
        nodesOf<ClassDeclaration>(
          DartSource.library(
            'lib/src/pages/implementations/dictionary_popup_webview.dart',
          ).units.first,
        ).singleWhere(
          (ClassDeclaration c) =>
              c.namePart.typeName.lexeme == 'MinePopupResult',
        );
    final Iterable<ConstructorDeclaration> constructors =
        nodesOf<ConstructorDeclaration>(type);
    expect(constructors, isNotEmpty);
    expect(
      constructors.where((ConstructorDeclaration c) => c.name == null),
      isEmpty,
      reason: '每个结局都要从命名构造里选一个，没成的必须带原因或声明已经说过',
    );
  });
}
