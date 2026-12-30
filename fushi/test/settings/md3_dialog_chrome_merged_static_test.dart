import 'package:analyzer/dart/ast/ast.dart'
    show
        Argument,
        ArgumentList,
        AstNode,
        ConditionalExpression,
        DoubleLiteral,
        Expression,
        InstanceCreationExpression,
        IntegerLiteral,
        MethodInvocation,
        ParenthesizedExpression,
        PrefixExpression;
import 'package:analyzer/dart/ast/token.dart' show Token;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../pages/reader_history_source_corpus.dart';

/// 合并守卫：MD3 对话框壳（FushiDialogFrame / FushiModalSheetFrame / 设计令牌）
/// 一致性静态守卫。原来每个对话框各占一个 *_md3_static_test.dart 文件，断言同形但
/// 各自钉死本文件差异化的 inline-state spacing / insetPadding / EdgeInsets 切片标记。
///
/// 【B 类要求型锚点整改，2026-08-01】本文件原来 43 条断言全部是
/// `expect(rawSource, contains('实现写法字面量'))`，四类塌陷同时存在：
///
/// 1. **零词法防护**：读的是原始源码。把 `FushiDialogFrame(` 写进任意一条注释，
///    整组要求型断言当场变绿——要求型锚点最典型的假绿。现在一律走 AST
///    （`DartSource`），注释与字符串里的同名文本不构成语法树节点。
/// 2. **锚点即写法**：`'FushiDialogFrame('` 漏命名构造器形态、又被
///    `XxxFushiDialogFrame(` 假命中；`'FushiDesignTokens.of(context)'` 把**局部
///    变量名** `context` 写进了契约；`'return IconButton(' / 'child: IconButton(' /
///    'trailing: IconButton(' / 'suffixIcon: IconButton('` 四条前缀只是为了绕开
///    `FushiIconButton(` 含子串 `IconButton(`，换个调用位置就整条漏。全部换成
///    [callsNamed]，四条前缀合并成一条「不得裸用 IconButton（含 `IconButton.filledTonal(`）」。
/// 3. **间距契约钉死拼写**：`contains('insetPadding: EdgeInsets.symmetric(')` +
///    `contains('horizontal: tokens.spacing.card')` + `contains('vertical: …')`
///    三条各自扫全文件（可以命中三个互不相干的位置），配一串
///    `isNot(contains('const EdgeInsets.symmetric(horizontal: 16, vertical: 16)'))`
///    ——后者只堵一种拼写，16 改成 20 就静默放行。换成 [namedArgumentNodes] 取出
///    每个 `insetPadding:` 的**实参 AST 表达式**，并在每个 `EdgeInsets` 调用上按
///    AST 实参节点判是否有裸非零数字：与换行、参数顺序、哪个 EdgeInsets 构造器
///    全部无关，且覆盖所有硬编码拼写而不是枚举出来的那几种。
/// 4. **窗口靠相邻声明**：`substring(0, indexOf('Widget _buildFetchTile'))` 把
///    **返回类型**写进了锚点；`_between(…, '下一个类名')` 只要下一个类改名或中间
///    插一个类就整体漂移。换成 [DartSource.typeDeclaration] 按 AST 取**类型声明**，
///    并把「谁负责什么」拆成各自作用域的断言。
void main() {
  test('判据本身：const 命名构造、条件分支与嵌套调用里的裸数字都认得出', () {
    bool hardcoded(String expr) => callsNamed(
      DartSource('final Object x = $expr;').unit,
      'EdgeInsets',
    ).any(_hasHardcodedSpacing);
    expect(hardcoded('const EdgeInsets.all(16)'), isTrue);
    expect(hardcoded('EdgeInsets.fromLTRB(12, 0, 12, 12)'), isTrue);
    expect(hardcoded('EdgeInsets.only(left: wide ? tokens.a : 8)'), isTrue);
    expect(hardcoded('EdgeInsets.all(math.max(16, x))'), isTrue);
    expect(hardcoded('EdgeInsets.all(tokens.spacing.card * 2)'), isFalse);
    expect(hardcoded('const EdgeInsets.only(left: 0)'), isFalse);
  });

  group('anki_handlebar_picker_dialog_md3_static', () {
    test('anki settings page uses MD3 spacing tokens for inline states', () {
      final DartSource src = DartSource.file(
        'lib/src/pages/implementations/anki_settings_page.dart',
      );
      // 契约是「设置页正文（含 inline state 行）的间距走令牌」，作用域就是页面
      // 的 State 类，而不是「文件开头到某个 helper 首现处」这段偶然切片。
      final AstNode pageScope = src.typeDeclaration('_AnkiSettingsBodyState');

      expect(
        callsNamed(pageScope, 'FushiDesignTokens'),
        isNotEmpty,
        reason: 'Anki 设置页正文的尺寸必须取自设计令牌',
      );
      _expectTokenDerivedSpacing(pageScope, 'Anki 设置页正文');
    });

    test(
      'anki handlebar picker dialog uses shared MD3 dialog chrome and tokens',
      () {
        final DartSource src = DartSource.file(
          'lib/src/pages/implementations/anki_settings_page.dart',
        );
        // 壳与 insetPadding 都在 State 类的 build 里；StatefulWidget 外壳类本身
        // 不含任何 chrome，锚到它会扫到空窗口。
        final AstNode dialogScope = src.typeDeclaration(
          '_AnkiHandlebarPickerDialogState',
        );

        _expectMd3DialogChrome(dialogScope, 'Anki handlebar 选择对话框');
        _expectTokenDerivedInsetPadding(dialogScope, 'Anki handlebar 选择对话框');
        _expectTokenDerivedSpacing(dialogScope, 'Anki handlebar 选择对话框');
      },
    );
  });

  group('audio_recorder_dialog_md3_static', () {
    test('audio recorder dialog uses shared MD3 dialog chrome and tokens', () {
      final AstNode scope = _readUnit(
        'lib/src/pages/implementations/audio_recorder_page.dart',
      );

      _expectMd3DialogChrome(scope, '录音对话框');
      _expectNoLegacySpacingFacade(scope, '录音对话框');
      _expectTokenDerivedInsetPadding(scope, '录音对话框');
      _expectTokenDerivedSpacing(scope, '录音对话框');
    });

    test('audio recorder player controls use shared MD3 icon buttons', () {
      final AstNode scope = _readUnit(
        'lib/src/pages/implementations/audio_recorder_page.dart',
      );

      _expectSharedIconButtons(scope, '录音对话框');
    });
  });

  group('book_profile_dialog_md3_static', () {
    test('book profile dialog owns shared MD3 dialog and sheet chrome', () {
      final DartSource history = DartSource.files(readerHistoryFiles());
      // 旧写法把「State 类 + Frame 类」拼成一段偶然区间（起点是 StatefulWidget、
      // 终点是**下一个**类名），谁改名都会漂。改成各自作用域各断言其职责。
      final AstNode stateScope = history.typeDeclaration(
        '_BookProfileDialogState',
      );
      final AstNode frameScope = history.typeDeclaration(
        'BookProfileDialogFrame',
      );

      expect(
        callsNamed(stateScope, 'BookProfileDialogFrame'),
        isNotEmpty,
        reason: '书籍 Profile 对话框必须经由共享 Frame 出壳',
      );
      expect(
        callsNamed(stateScope, 'adaptiveAlertDialog'),
        isEmpty,
        reason: '书籍 Profile 对话框不得回到旧 adaptiveAlertDialog 工厂',
      );
      _expectMd3DialogChrome(
        frameScope,
        'BookProfileDialogFrame',
        requireTokens: false,
      );
    });
  });

  group('crop_image_dialog_md3_static', () {
    test(
      'crop image dialog uses shared MD3 dialog chrome and token spacing',
      () {
        final AstNode scope = _readUnit(
          'lib/src/pages/implementations/crop_image_dialog_page.dart',
        );

        _expectMd3DialogChrome(scope, '裁剪图片对话框');
        _expectNoLegacySpacingFacade(scope, '裁剪图片对话框');
      },
    );
  });

  group('dictionary_settings_dialog_md3_static', () {
    test(
      'dictionary settings dialogs use shared MD3 dialog chrome and tokens',
      () {
        final AstNode scope = _readUnit(
          'lib/src/pages/implementations/dictionary_settings_dialog_page.dart',
        );

        _expectMd3DialogChrome(scope, '词典设置对话框');
        _expectTokenDerivedInsetPadding(scope, '词典设置对话框');
        _expectTokenDerivedSpacing(scope, '词典设置对话框');
      },
    );

    test('audio source controls use shared MD3 icon buttons', () {
      final AstNode scope = _readUnit(
        'lib/src/pages/implementations/dictionary_settings_dialog_page.dart',
      );

      _expectSharedIconButtons(scope, '词典设置对话框');
      expect(
        countExpressions(scope, 'VisualDensity.compact'),
        0,
        reason: '词典设置对话框的行密度由共享组件决定，不得逐处压缩',
      );
    });
  });

  group('media_source_picker_dialog_md3_static', () {
    test('media source picker uses shared MD3 dialog shell', () {
      final AstNode scope = _readUnit(
        'lib/src/pages/implementations/media_source_picker_dialog_page.dart',
      );

      _expectMd3DialogChrome(scope, '媒体来源选择对话框', requireTokens: false);
      expect(
        callsNamed(scope, 'FushiListItem'),
        isNotEmpty,
        reason: '媒体来源选择对话框的行必须用共享 FushiListItem',
      );
      _expectNoLegacySpacingFacade(scope, '媒体来源选择对话框');
    });
  });

  group('example_sentences_dialog_md3_static', () {
    test('example sentences dialog uses shared MD3 dialog and card chrome', () {
      final AstNode scope = _readUnit(
        'lib/src/pages/implementations/example_sentences_dialog_page.dart',
      );

      _expectMd3DialogChrome(scope, '例句对话框');
      expect(
        callsNamed(scope, 'FushiCard'),
        isNotEmpty,
        reason: '例句卡片必须用共享 FushiCard',
      );
      _expectNoLegacySpacingFacade(scope, '例句对话框');
      // 裸 Container / GestureDetector 是「自己糊一套卡片与点击态」的形态；
      // 走 AST 调用名后不再顺带禁掉 AnimatedContainer 这类不相干的更长名字。
      expect(
        callsNamed(scope, 'Container'),
        isEmpty,
        reason: '例句对话框不得用裸 Container 自造卡片外观',
      );
      expect(
        callsNamed(scope, 'GestureDetector'),
        isEmpty,
        reason: '例句对话框的点击态必须走共享组件的水波纹',
      );
    });
  });

  group('profile_management_dialog_md3_static', () {
    test(
      'profile management dialogs use shared MD3 dialog chrome and tokens',
      () {
        final AstNode scope = _readUnit(
          'lib/src/pages/implementations/profile_management_page.dart',
        );

        _expectMd3DialogChrome(scope, 'Profile 管理对话框');
        _expectTokenDerivedInsetPadding(scope, 'Profile 管理对话框');
        _expectTokenDerivedSpacing(scope, 'Profile 管理对话框');
      },
    );

    test('profile action buttons use shared MD3 icon buttons', () {
      final DartSource src = DartSource.file(
        'lib/src/pages/implementations/profile_management_page.dart',
      );
      // 旧窗口终点是 `indexOf('@visibleForTesting', …)`——一个与本类无关的注解，
      // 谁在后面加/删一个 @visibleForTesting 就整体改形。
      final AstNode actionScope = src.typeDeclaration('_ProfileActionButton');

      _expectSharedIconButtons(actionScope, 'Profile 操作按钮');
      expect(
        countExpressions(actionScope, 'VisualDensity.compact'),
        0,
        reason: 'Profile 操作按钮的密度由共享 FushiIconButton 决定',
      );
    });
  });

  group('tag_management_dialog_md3_static', () {
    test('tag management dialogs use shared MD3 dialog chrome and tokens', () {
      final AstNode scope = _readUnit(
        'lib/src/pages/implementations/tag_management_page.dart',
      );

      _expectMd3DialogChrome(scope, '标签管理对话框');
      _expectTokenDerivedInsetPadding(scope, '标签管理对话框');
      _expectTokenDerivedSpacing(scope, '标签管理对话框');
    });
  });

  group('text_segmentation_dialog_md3_static', () {
    test('text segmentation dialog uses shared MD3 dialog and chip chrome', () {
      final AstNode scope = _readUnit(
        'lib/src/pages/implementations/text_segmentation_dialog_page.dart',
      );

      _expectMd3DialogChrome(scope, '分词对话框', requireTokens: false);
      expect(
        callsNamed(scope, 'FushiSelectableChip'),
        isNotEmpty,
        reason: '分词对话框的词块必须用共享 FushiSelectableChip',
      );
      _expectNoLegacySpacingFacade(scope, '分词对话框');
      expect(
        callsNamed(scope, 'Container'),
        isEmpty,
        reason: '分词对话框不得用裸 Container 自造词块外观',
      );
    });
  });

  group('websocket_dialog_md3_static', () {
    test('websocket dialog uses shared MD3 dialog chrome', () {
      final AstNode scope = _readUnit(
        'lib/src/pages/implementations/websocket_dialog_page.dart',
      );

      _expectMd3DialogChrome(scope, 'WebSocket 对话框');
      _expectNoLegacySpacingFacade(scope, 'WebSocket 对话框');
    });
  });
}

AstNode _readUnit(String path) => DartSource.file(path).unit;

/// [expr] 是纯数字字面量（允许一元负号与括号包裹）时返回其数值；含令牌 / 算式等
/// 任何别的成分返回 null。
double? _bareNumericLiteral(Expression expr) => switch (expr) {
  IntegerLiteral(:final int? value) => value?.toDouble(),
  DoubleLiteral(:final double value) => value,
  ParenthesizedExpression(:final Expression expression) => _bareNumericLiteral(
    expression,
  ),
  PrefixExpression(:final Token operator, :final Expression operand)
      when operator.lexeme == '-' =>
    switch (_bareNumericLiteral(operand)) {
      final double v => -v,
      null => null,
    },
  _ => null,
};

/// [call] 的实参列表里是否有**硬编码的非零间距**（含条件表达式的分支与嵌套调用的实参：
/// `all(compact ? 8 : 16)`、`all(math.max(16, x))` 同样是硬编码）。
///
/// 两个有意的放行：
/// - `0`：零不是「魔法尺寸」，是「此边不留白」，写 `tokens.spacing.none` 没有意义；
/// - `tokens.spacing.card * 2`：以令牌为基准的算式仍然是令牌派生的，只有裸数字
///   占满一整个实参槽位才算硬编码。
///
/// 契约是「间距来自设计令牌」，不是「表达式里不许出现数字」——后者会在下一次
/// 合法重构时变成假红。
bool _hasHardcodedSpacing(Expression call) {
  final ArgumentList? args = switch (call) {
    MethodInvocation(:final ArgumentList argumentList) => argumentList,
    InstanceCreationExpression(:final ArgumentList argumentList) =>
      argumentList,
    _ => null,
  };
  if (args == null) return false;
  for (final Argument arg in args.arguments) {
    if (_isHardcodedSlot(arg.argumentExpression)) return true;
  }
  return false;
}

/// 一个实参槽位的取值是否可能是裸的非零数字。
bool _isHardcodedSlot(Expression slot) {
  if (slot is ParenthesizedExpression) return _isHardcodedSlot(slot.expression);
  if (slot is ConditionalExpression) {
    return _isHardcodedSlot(slot.thenExpression) ||
        _isHardcodedSlot(slot.elseExpression);
  }
  final double? value = _bareNumericLiteral(slot);
  if (value != null) return value != 0;
  return _hasHardcodedSpacing(slot);
}

/// 该作用域内所有 `EdgeInsets` 构造都不得带裸数字实参。
///
/// 这一条顶掉旧守卫里逐条枚举的禁止型字面量
/// （`const EdgeInsets.symmetric(horizontal: 16, vertical: 16)` /
/// `fromLTRB(12, 0, 12, 12)` / `all(16)` …）：那些只堵住**被枚举到的那几种拼写**，
/// 把 16 改成 20、或换一个构造器就静默放行。改成对每个 `EdgeInsets` AST 调用做结构判据，
/// 覆盖全部硬编码写法，且不因换行/参数顺序变假。
void _expectTokenDerivedSpacing(AstNode scope, String label) {
  for (final Expression call in callsNamed(scope, 'EdgeInsets')) {
    expect(
      _hasHardcodedSpacing(call),
      isFalse,
      reason: '$label 的间距不得硬编码（一律走 tokens.spacing），实际是：${call.toSource()}',
    );
  }
}

void _expectMd3DialogChrome(
  AstNode scope,
  String label, {
  bool requireTokens = true,
}) {
  expect(
    callsNamed(scope, 'FushiDialogFrame'),
    isNotEmpty,
    reason: '$label 必须用共享 MD3 对话框壳',
  );
  expect(
    callsNamed(scope, 'FushiModalSheetFrame'),
    isNotEmpty,
    reason: '$label 必须用共享 MD3 底部弹层壳',
  );
  expect(
    callsNamed(scope, 'adaptiveAlertDialog'),
    isEmpty,
    reason: '$label 不得回到旧 adaptiveAlertDialog 工厂',
  );
  if (requireTokens) {
    expect(
      callsNamed(scope, 'FushiDesignTokens'),
      isNotEmpty,
      reason: '$label 的尺寸必须取自设计令牌（`.of(context)` 的变量名不入契约）',
    );
  }
}

/// 对话框的 `insetPadding` 必须取自设计令牌。
///
/// 断言的是**实参表达式本身**，不是它在文件里的拼写：既覆盖所有硬编码写法
/// （不止旧守卫枚举的那两三种），也不会因为换行、参数顺序或换个 EdgeInsets
/// 构造器而变假。
void _expectTokenDerivedInsetPadding(AstNode scope, String label) {
  final List<Expression> values = namedArgumentNodes(scope, 'insetPadding');
  expect(values, isNotEmpty, reason: '$label 的对话框必须显式给出 insetPadding');
  for (final Expression value in values) {
    expect(
      value.toSource().contains('tokens.spacing.'),
      isTrue,
      reason:
          '$label 的 insetPadding 必须取自 tokens.spacing，实际是：${value.toSource()}',
    );
  }
}

/// 旧的 `Spacing.of(context)` 间距门面已被设计令牌取代，不得复活。
void _expectNoLegacySpacingFacade(AstNode scope, String label) {
  expect(
    callsNamed(scope, 'Spacing'),
    isEmpty,
    reason: '$label 不得回到旧 Spacing 门面，间距统一走 FushiDesignTokens',
  );
}

/// 图标按钮必须走共享 FushiIconButton 或 M3E FushiIconButtonControl。
///
/// 旧守卫写成 `isNot(contains('return IconButton('))` 等四条**调用位置前缀**，
/// 唯一目的是绕开「`FushiIconButton(` 含子串 `IconButton(`」；代价是换个调用位置
/// （`actions: <Widget>[IconButton(...)]`）就整条漏，也匹配不到
/// `IconButton.filledTonal(`。按 AST 调用名判据一条顶四条，且严格更强。
void _expectSharedIconButtons(AstNode scope, String label) {
  expect(
    callsNamed(scope, 'FushiIconButton').isNotEmpty ||
        callsNamed(scope, 'FushiIconButtonControl').isNotEmpty,
    isTrue,
    reason: '$label 必须用共享 FushiIconButton / FushiIconButtonControl',
  );
  expect(
    callsNamed(scope, 'IconButton'),
    isEmpty,
    reason: '$label 不得裸用 IconButton（含 IconButton.filledTonal 等命名构造器）',
  );
}
