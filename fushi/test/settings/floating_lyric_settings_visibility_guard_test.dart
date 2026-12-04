import 'package:analyzer/dart/ast/ast.dart'
    show
        Expression,
        FunctionExpression,
        ExpressionFunctionBody,
        SimpleIdentifier;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// Guards the settings-panel visibility of the desktop floating-subtitle
/// controls (TODO-038). The bug: the three floating-lyric items were gated to
/// `Platform.isAndroid`, so Windows desktop users — whose runner-owned strip is
/// fully supported — never saw the switch and the feature looked broken /
/// "permission gated". These guards pin that the gate now also allows Windows.
/// The `app_icon` picker likewise now allows Windows (runtime window/taskbar
/// icon switching — preset + custom image), so its gate widened from
/// Android-only too.
///
/// Everything is read off the parsed AST (`test/helpers/dart_decl_ast.dart`):
/// the `visible:` gate is the named argument of the one call carrying the
/// item's `id:`, and a named predicate is resolved to its declaration node.
/// A commented-out decoy declaration or a commented-out gate is not an AST
/// node, so neither can satisfy the guard.
void main() {
  late List<DartSource> schema;
  late DartSource appIconApply;

  setUpAll(() {
    // TODO-586　floating_lyric 四项搬到 listening 领域文件，app_icon 在 appearance
    // 领域文件；两份都解析，按 id 找各自的 item。
    schema = <DartSource>[
      DartSource.file('lib/src/settings/settings_schema_listening.dart'),
      DartSource.file('lib/src/settings/settings_schema_appearance.dart'),
    ];
    appIconApply = DartSource.file('lib/src/utils/misc/app_icon_apply.dart');
  });

  /// The named arguments of the settings item with [id] (exactly one item).
  Map<String, Expression> itemArgs(String id) {
    final List<DartSource> owners = <DartSource>[
      for (final DartSource src in schema)
        if (countExpressions(src.unit, "'$id'") > 0) src,
    ];
    expect(owners, hasLength(1), reason: 'Item $id must exist in the schema.');
    return owners.single.namedArgumentsOfCallWith(
      owners.single.unit,
      'id',
      "'$id'",
    );
  }

  /// The item's `visible:` gate, normalized (whitespace / trailing commas off).
  String visibleOf(String id) {
    final Expression? visible = itemArgs(id)['visible'];
    expect(visible, isNotNull, reason: '$id must declare a visible gate.');
    return normalizeCode(visible!.toSource());
  }

  final String androidOnly = normalizeCode('(_) => Platform.isAndroid');

  group('floating-lyric settings visibility', () {
    const List<String> floatingIds = <String>[
      'listening.floating_lyric',
      'listening.floating_lyric_font_size',
      'listening.floating_lyric_text_opacity',
      'listening.floating_lyric_button_bg_opacity',
      'listening.floating_lyric_corner_radius',
      'listening.floating_lyric_width',
      'listening.floating_lyric_visible_lines',
      'listening.floating_lyric_color_text',
      'listening.floating_lyric_color_background',
      // TODO-576: 背景透明度滑杆也要跟字号一样在 Windows 桌面可见。
      'listening.floating_lyric_bg_opacity',
      'listening.floating_lyric_click_lookup',
    ];

    for (final String id in floatingIds) {
      test('$id is visible on Windows desktop, not Android-only', () {
        final String visible = visibleOf(id);
        // 总开关内联写判据；其余参数项统一走 _floatingLyricOn（下面单独钉它
        // 的定义同时放行两端并跟随开关）。
        expect(
          <String>[
            normalizeCode('(_) => FloatingLyricChannel.supported'),
            '_floatingLyricOn',
          ],
          contains(visible),
          reason:
              '$id must be visible on every platform with a native back-end '
              '(Android / Windows / macOS, FloatingLyricChannel.supported).',
        );
        expect(
          visible,
          isNot(androidOnly),
          reason: '$id must not be gated to Android only.',
        );
      });
    }

    test(
      'the enable switch stays reachable while styling follows enabled state',
      () {
        expect(
          visibleOf('listening.floating_lyric'),
          isNot(contains('showFloatingLyric')),
          reason:
              'The switch must remain reachable after disabling the feature.',
        );
        for (final String id in floatingIds.skip(1)) {
          expect(
            visibleOf(id),
            '_floatingLyricOn',
            reason:
                '$id is a feature parameter; evaluate enabled state at render time.',
          );
        }
        expect(
          normalizeCode(
            schema.first.arrowExpression('_floatingLyricOn').toSource(),
          ),
          normalizeCode(
            'FloatingLyricChannel.supported && c.appModel.prefsRepo.showFloatingLyric',
          ),
        );
      },
    );

    test('app_icon picker is visible on Android and Windows', () {
      final Expression? visible = itemArgs('appearance.app_icon')['visible'];
      // The item's `visible:` gate is either the platform expression itself or
      // a single named predicate (O3: the schema and the CLI escape hatch share
      // `appIconSwitchSupported`). Resolve the named form to its declaration so
      // the guard pins the same platform set whichever way it is spelled.
      expect(
        visible,
        isA<FunctionExpression>(),
        reason: 'app_icon must declare a `(_) => <gate>` visible gate.',
      );
      final Object gateBody = (visible! as FunctionExpression).body;
      expect(gateBody, isA<ExpressionFunctionBody>());
      Expression gate = (gateBody as ExpressionFunctionBody).expression;
      if (gate is SimpleIdentifier) {
        gate = appIconApply.arrowExpression(gate.name);
      }
      expect(
        normalizeCode(gate.toSource()),
        normalizeCode('hostPlatform.isAndroid || hostPlatform.isWindows'),
        reason:
            'app_icon picker now supports Windows runtime icon switching '
            '(preset + custom image), so its gate widened from Android-only.',
      );
      // Must not be regated to Android-only.
      expect(
        normalizeCode(visible.toSource()),
        isNot(androidOnly),
        reason: 'app_icon must not be gated to Android only.',
      );
    });
  });
}
