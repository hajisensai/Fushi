// tests-for-changes: fushi/lib/src/onboarding/**

import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../tool/i18n_source.dart';
import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_guard.dart';

/// 首次启动向导（onboarding）的本地化守卫（issue #2716：非中文系统的用户反馈
/// 「onboarding 有些地方没翻译」）。
///
/// 实测根因有两类，各钉一条：
///  1. **译文缺失**：向导里 39 个 key 在 15 种非中英语言里存的是英文原文（i18n_sync
///     `--add` 只写 en/zh，其余语言先填英文，之后没人补），i18n 完整性测试只查 key 齐不齐，
///     查不出「值就是英文」。这里对**向导实际用到的每个 key**（源码里 `t.<key>` 现场枚举
///     + 全部 `onboarding_*` key）断言：非英语语言的值不得与英文逐字相同，除非在
///     [_kIdenticalAllowed] 里写明这个词在该语言里本来就这么写（品牌名 / 外来词）。
///  2. **写死在代码里的界面文字**：向导源码里不得有直接塞进 `Text(...)` / `title:` 等
///     可见位置的字面量，也不得有任何 CJK 字面量（原先 `AnkiConnect（host:port）` 的全角
///     括号对所有语言都生效）。
void main() {
  Map<String, String> readLocale(String locale) => appI18nTable(locale);

  List<File> onboardingSources() {
    final List<File> files =
        Directory(p.join('lib', 'src', 'onboarding'))
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.dart'))
            .toList()
          ..add(
            File(
              p.join(
                'lib',
                'src',
                'pages',
                'implementations',
                'onboarding_wizard_page.dart',
              ),
            ),
          );
    files.sort((File a, File b) => a.path.compareTo(b.path));
    return files;
  }

  test('onboarding keys are actually translated in every locale', () {
    final Map<String, String> en = readLocale('en');
    final Set<String> keys = <String>{
      for (final String key in en.keys)
        if (key.startsWith('onboarding_')) key,
    };
    for (final File file in onboardingSources()) {
      final CompilationUnit unit = parseString(
        content: file.readAsStringSync(),
        throwIfDiagnostics: false,
      ).unit;
      for (final String key in _referencedI18nKeys(unit)) {
        if (en.containsKey(key)) keys.add(key);
      }
    }
    expectScanScale(
      keys.length,
      what: 'onboarding i18n keys',
      atLeast: 200,
      measured: 270,
    );

    final List<String> locales = appI18nLocales()..remove('en');
    expectScanScale(
      locales.length,
      what: 'translation files',
      atLeast: 14,
      measured: 16,
    );

    final List<String> untranslated = <String>[];
    for (final String lang in locales) {
      final Map<String, String> values = readLocale(lang);
      for (final String key in keys.toList()..sort()) {
        final Object? english = en[key];
        if (english is! String || !_hasWords(english)) continue;
        if (values[key] != english) continue;
        if (_kIdenticalAllowed[key]?.contains(lang) ?? false) continue;
        if (_kIdenticalAllowed[key]?.contains('*') ?? false) continue;
        untranslated.add('$lang: $key = "$english"');
      }
    }
    expect(
      untranslated,
      isEmpty,
      reason:
          'onboarding strings still carry the English text in a non-English '
          'locale. Translate them with dart fushi/tool/i18n_sync.dart --set '
          '<key> <lang> <text>; only list a key in _kIdenticalAllowed when the word is '
          'genuinely spelled the same in that language.\n'
          '${untranslated.join('\n')}',
    );
  });

  test('allowlist entries are still needed (no stale exemptions)', () {
    final Map<String, String> en = readLocale('en');
    final List<String> stale = <String>[];
    _kIdenticalAllowed.forEach((String key, Set<String> langs) {
      for (final String lang in langs) {
        if (lang == '*') continue;
        final Map<String, String> values = readLocale(lang);
        if (values[key] != en[key]) stale.add('$lang: $key');
      }
    });
    expect(
      stale,
      isEmpty,
      reason: 'drop allowlist entries that are translated now: $stale',
    );
  });

  test('no hard-coded user-visible text in onboarding sources', () {
    final List<File> files = onboardingSources();
    expectScanScale(
      files.length,
      what: 'onboarding source files',
      atLeast: 10,
      measured: 13,
    );
    final List<String> hits = <String>[];
    for (final File file in files) {
      final String name = p.basename(file.path);
      final String source = file.readAsStringSync();
      for (final String hit in findVisibleLiterals(source)) {
        if (_kBrandLiterals.contains(hit)) continue;
        hits.add('$name: visible literal "$hit"');
      }
      if (!_kCjkLiteralFiles.contains(name)) {
        for (final String hit in findCjkLiterals(source)) {
          hits.add('$name: CJK literal "$hit"');
        }
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          'user-visible onboarding text must come from i18n (t.<key>); '
          'add keys with `dart run tool/i18n_sync.dart --add`.\n'
          '${hits.join('\n')}',
    );
  });

  group('literal detectors catch synthetic violations', () {
    test('visible-position literals', () {
      expect(findVisibleLiterals("Text('Next step')"), <String>['Next step']);
      expect(findVisibleLiterals('Text(\n  "Skip",\n)'), <String>['Skip']);
      expect(findVisibleLiterals("title: 'Learn a language',"), <String>[
        'Learn a language',
      ]);
      expect(findVisibleLiterals("tooltip: 'Close'"), <String>['Close']);
      expect(findVisibleLiterals("label: 'Hello ' + name"), <String>['Hello ']);
      expect(findVisibleLiterals("final r = (title: 'Welcome');"), <String>[
        'Welcome',
      ]);
      // 纯插值 / 数字 / 符号不是界面文字。
      expect(findVisibleLiterals(r"label: '${current + 1} / $total'"), isEmpty);
      expect(findVisibleLiterals('Text(t.onboarding_skip)'), isEmpty);
      // 注释里的不算。
      expect(findVisibleLiterals("// Text('Next step')"), isEmpty);
    });

    test('CJK literals', () {
      expect(findCjkLiterals("return 'AnkiConnect（\$host）';"), <String>[
        'AnkiConnect（\$host）',
      ]);
      expect(findCjkLiterals("final String s = '下一步';"), <String>['下一步']);
      // #2716 修复前的原文：相邻字面量拼接 + 插值里的全角括号。
      expect(
        findCjkLiterals(
          "return 'AnkiConnect'\n"
          "    '（\${settings.ankiConnectHost}:\${settings.ankiConnectPort}）';",
        ),
        isNotEmpty,
      );
      // 注释里的中文不算字面量。
      expect(findCjkLiterals('// 下一步\nfinal int x = 1;'), isEmpty);
      expect(findCjkLiterals("final String s = 'plain';"), isEmpty);
    });
  });
}

/// 值与英文逐字相同、但在该语言里本来就这么写的条目。`*` = 所有语言（纯品牌名）。
const Map<String, Set<String>> _kIdenticalAllowed = <String, Set<String>>{
  // 产品名。
  'onboarding_review_anki_title': <String>{'*'},
  // 拉丁字母语言里 Manga / Video / Galgames 就是本地写法（外来词）。
  'onboarding_feature_manga': <String>{
    'de',
    'es',
    'fr',
    'id',
    'it',
    'nl',
    'tr',
  },
  'onboarding_feature_video': <String>{'de', 'id', 'it', 'nl', 'tr', 'vi'},
  'onboarding_feature_games': <String>{'de', 'es', 'fr', 'nl', 'pt-BR'},
  'onboarding_action_badge_optional': <String>{'de'},
  'onboarding_permission_notifications_label': <String>{'fr'},
  'onboarding_step_backup_title': <String>{'it', 'pt-BR'},
  'nav_web': <String>{'de', 'it', 'nl'},
  // 外部服务名 + 括号插值，没有可译的词；括号写法由各语言自己的值决定。
  'onboarding_anki_backend_ankiconnect': <String>{'*'},
};

/// 在线服务列表里的服务名（品牌，不翻译）。
const Set<String> _kBrandLiterals = <String>{
  'AniDB',
  'MAL / Jikan · AniList',
  'TMDB',
  'Jimaku',
  'OpenSubtitles',
  'SubDL',
  'DanDanPlay',
  'Torznab · Jellyfin / Emby · OPDS',
};

/// 允许出现 CJK 字面量的文件：示例句按**学习语言**给出（日 / 中 / 韩原文本身就是内容，
/// 不是界面文字）。
const Set<String> _kCjkLiteralFiles = <String>{'onboarding_sample_text.dart'};

bool _hasWords(String value) => RegExp(
  r'[A-Za-z]{3,}',
).hasMatch(value.replaceAll(RegExp(r'\$\{[^}]*\}|\$\w+'), ''));

/// 从语法树里收集所有 `t.<key>` 成员访问与调用名（忽略注释）。
Set<String> _referencedI18nKeys(CompilationUnit unit) {
  final Set<String> found = <String>{};
  for (final PrefixedIdentifier p in nodesOf<PrefixedIdentifier>(unit)) {
    if (p.thisOrAncestorOfType<Comment>() != null) continue;
    if (p.prefix.name == 't') found.add(p.identifier.name);
  }
  for (final PropertyAccess p in nodesOf<PropertyAccess>(unit)) {
    if (p.thisOrAncestorOfType<Comment>() != null) continue;
    if (receiverOf(p) case SimpleIdentifier(name: 't')) {
      found.add(p.propertyName.name);
    }
  }
  for (final MethodInvocation m in nodesOf<MethodInvocation>(unit)) {
    if (m.thisOrAncestorOfType<Comment>() != null) continue;
    if (receiverOf(m) case SimpleIdentifier(name: 't')) {
      found.add(m.methodName.name);
    }
  }
  return found;
}

const Set<String> _visibleTextWidgets = <String>{
  'Text',
  'SelectableText',
  'FushiSelectableText',
  'Tooltip',
};

const Set<String> _visibleTextLabels = <String>{
  'title',
  'subtitle',
  'label',
  'labelText',
  'hintText',
  'helperText',
  'tooltip',
  'message',
  'semanticLabel',
  'semanticsLabel',
  'description',
  'actionLabel',
};

CompilationUnit _parseSourceOrCallArg(String source) {
  final ParseStringResult direct = parseString(
    content: source,
    throwIfDiagnostics: false,
  );
  if (direct.errors.isEmpty) return direct.unit;
  final ParseStringResult wrapped = parseString(
    content: 'void _snippet() { _(\n$source\n); }',
    throwIfDiagnostics: false,
  );
  return wrapped.errors.length < direct.errors.length
      ? wrapped.unit
      : direct.unit;
}

({String staticText, String fullText})? _extractLiteralParts(Expression expr) {
  final Expression x = expr.unParenthesized;
  switch (x) {
    case SimpleStringLiteral():
      return (staticText: x.value, fullText: x.value);
    case StringInterpolation():
      final StringBuffer staticBuf = StringBuffer();
      final StringBuffer fullBuf = StringBuffer();
      for (final InterpolationElement e in x.elements) {
        switch (e) {
          case InterpolationString():
            staticBuf.write(e.value);
            fullBuf.write(e.value);
          case InterpolationExpression():
            fullBuf.write(e.toSource());
          default:
            break;
        }
      }
      return (staticText: staticBuf.toString(), fullText: fullBuf.toString());
    case AdjacentStrings():
      final StringBuffer staticBuf = StringBuffer();
      final StringBuffer fullBuf = StringBuffer();
      for (final StringLiteral part in x.strings) {
        final ({String staticText, String fullText})? sub =
            _extractLiteralParts(part);
        if (sub == null) return null;
        staticBuf.write(sub.staticText);
        fullBuf.write(sub.fullText);
      }
      return (staticText: staticBuf.toString(), fullText: fullBuf.toString());
    // `'Hello ' + name` / `'Hello'.toUpperCase()`：开头那段字面量同样会显示出来。
    case BinaryExpression():
      return _extractLiteralParts(x.leftOperand);
    case MethodInvocation() || PropertyAccess():
      final Expression? receiver = receiverOf(x);
      return receiver == null ? null : _extractLiteralParts(receiver);
    default:
      return null;
  }
}

/// 落在可见位置（`Text(` 首参、`title:` / `label:` 等命名参数）的字面量，
/// 内容至少含一个由字母组成的词（插值与符号剔除后）。
List<String> findVisibleLiterals(String source) {
  final CompilationUnit unit = _parseSourceOrCallArg(source);
  final List<String> hits = <String>[];
  void check(Expression expr) {
    final ({String staticText, String fullText})? parts = _extractLiteralParts(
      expr,
    );
    if (parts != null && _hasLetters(parts.staticText)) {
      hits.add(parts.fullText);
    }
  }

  for (final AstNode node in nodesOf<AstNode>(unit)) {
    switch (node) {
      case MethodInvocation()
          when _visibleTextWidgets.contains(node.methodName.name):
        final NodeList<Argument> args = node.argumentList.arguments;
        if (args.isNotEmpty && args.first is! NamedArgument) {
          check(args.first.argumentExpression);
        }
      case InstanceCreationExpression()
          when constructedNameOf(node).constructor == null &&
              _visibleTextWidgets.contains(constructedNameOf(node).type):
        final NodeList<Argument> args = node.argumentList.arguments;
        if (args.isNotEmpty && args.first is! NamedArgument) {
          check(args.first.argumentExpression);
        }
      case NamedArgument() when _visibleTextLabels.contains(node.name.lexeme):
        check(node.argumentExpression);
      case RecordLiteralNamedField()
          when _visibleTextLabels.contains(node.name.lexeme):
        check(node.fieldExpression);
      default:
        break;
    }
  }
  return hits;
}

bool _hasLetters(String literal) =>
    RegExp(r'\p{L}{2,}', unicode: true).hasMatch(literal);

/// 字符串字面量内容里出现的 CJK 字符（含全角标点）。按词法区分字面量与注释：
/// [maskComments] 与 [maskCommentsAndStrings] 的差异位即字面量内容。
List<String> findCjkLiterals(String source) {
  final String withStrings = maskComments(source);
  final String withoutStrings = maskCommentsAndStrings(source);
  final RegExp cjk = RegExp(r'[　-ヿ㐀-鿿가-힯＀-￯]');
  final List<String> hits = <String>[];
  final StringBuffer run = StringBuffer();
  void flush() {
    // 掩码也覆盖了引号本身，差异段两端带着引号；去掉后才是字面量内容。
    final String literal = run.toString().replaceAll(
      RegExp(r'''^['"]+|['"]+$'''),
      '',
    );
    if (cjk.hasMatch(literal)) hits.add(literal);
    run.clear();
  }

  for (int i = 0; i < withStrings.length; i++) {
    if (withStrings[i] != withoutStrings[i] && withStrings[i] != '\n') {
      run.write(withStrings[i]);
    } else if (run.isNotEmpty) {
      flush();
    }
  }
  if (run.isNotEmpty) flush();
  return hits;
}
