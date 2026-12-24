import 'package:analyzer/dart/ast/ast.dart' show Expression, FunctionExpression;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-2616：**结构性**阅读设置（改完要重建 WebView 的那些）的 `onChanged` 必须
/// `await` 异步 setter，再调 `notifyReaderLayoutChanged`。
///
/// 不 await 的后果不是「重载读到旧设置」——`ReaderSettings._set` 第一行就同步写
/// 内存缓存、读侧 `_get` 直接读缓存，重载怎么排都拿得到新值。真正错位的是**两个
/// 钩子的先后**：setter 内部在 `await` 持久化之后才 `onSettingsChangedLive`
/// （CSS 重注入），不 await 就变成「先结构重载 → 重载途中迟到的 CSS 重注入打进
/// 正在重建的 WebView」；iOS 的 WKWebView 重载慢、窗口更宽，表现为切了模式却还是
/// 旧布局。
///
/// 这批项在源码里曾经是两种写法并存（10 处 async + 8 处 fire-and-forget），守卫
/// 把它们钉齐：新增结构性设置照抄同一形状。
void main() {
  final DartSource ast = DartSource.library(
    'lib/src/settings/settings_schema_reading.dart',
  );

  /// 按 `id` 定位设置项构造调用（`SettingsSegmentedItem` / `SettingsSwitchItem`）。
  Expression itemOf(String id) {
    final List<Expression> candidates = <Expression>[
      ...callsNamed(ast.unit, 'SettingsSegmentedItem'),
      ...callsNamed(ast.unit, 'SettingsSwitchItem'),
    ];
    final List<Expression> matches = candidates
        .where(
          (Expression e) =>
              sameCode(namedArgumentsOf(e)['id']?.toSource() ?? '', "'$id'"),
        )
        .toList();
    expect(matches, hasLength(1), reason: 'missing settings item $id');
    return matches.single;
  }

  for (final (String id, String setter) in <(String, String)>[
    ('reading_display.view_mode', 'setReaderViewMode'),
    ('reading_display.follow_book_layout', 'setReaderFollowBookLayout'),
    ('reading_display.writing_mode', 'setReaderWritingMode'),
    ('reading_display.spread_mode', 'setReaderSpreadMode'),
    ('reading_display.spread_direction', 'setReaderSpreadDirection'),
    ('reading_display.page_columns', 'setReaderPageSpread'),
    (
      'reading_display.prioritize_reader_styles',
      'setReaderPrioritizeReaderStyles',
    ),
    ('reading_display.blur_images', 'setReaderBlurImages'),
    ('reading_display.merge_image_pages', 'setReaderMergeImagePages'),
  ]) {
    test('$id awaits $setter before layout reload', () {
      final Expression item = itemOf(id);
      final Expression? onChanged = namedArgumentsOf(item)['onChanged'];
      expect(onChanged, isA<FunctionExpression>());
      final FunctionExpression fn = onChanged! as FunctionExpression;
      expect(
        fn.body.isAsynchronous,
        isTrue,
        reason: '回调必须是 async，否则 await 写不进去',
      );
      final String body = ast.code(fn.body);
      final int awaitSetter = body.indexOf('await c.readerSource.$setter');
      final int notify = body.indexOf('notifyReaderLayoutChanged(c)');
      expect(awaitSetter, greaterThanOrEqualTo(0));
      expect(notify, greaterThan(awaitSetter));
    });
  }

  test('结构性设置没有漏网的 fire-and-forget 写法', () {
    // `notifyReaderLayoutChanged(c)` 之前的那一行若是裸 `c.readerSource.setX(`
    // （无 await），就是本 bug 的形状。
    final List<String> lines = ast.code(ast.unit).split('\n');
    final List<String> offenders = <String>[];
    for (int i = 1; i < lines.length; i++) {
      if (!lines[i].contains('notifyReaderLayoutChanged(c)')) continue;
      final String previous = lines[i - 1].trim();
      if (previous.startsWith('c.readerSource.set')) {
        offenders.add(previous);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: '这些 setter 返回 Future，必须 await 后再触发重载：$offenders',
    );
  });
}
