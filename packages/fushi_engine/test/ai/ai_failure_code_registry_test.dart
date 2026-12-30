// BUG-6912：新短码 `reasoning_conflict` 抛出去了，却没人决定它停不停批，自动整理对
// 每个条目重发一次注定被拒的请求。短码登记在 [AiFailureCode]：停批是必填参数，
// 界面文案穷举枚举；这里守住「抛出去的短码都登记过」。
import 'dart:io';

import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:test/test.dart';

/// 构造实参是运行期变量的地方：原样转交别处已经产出的短码，静态认不出取值。
const Set<String> _passThrough = <String>{
  // 主机回的短码（主机可能比本机新）。
  'packages/fushi_engine/lib/ai/ai_relay.dart: error',
  // 重读统计里记下的 `AiChatFailure.message`。
  'fushi/lib/src/media/manga/ocr/manga_ai_ocr_stream.dart: failure',
};

/// 向上找到仓库根。
Directory _repoRoot() {
  Directory dir = Directory.current.absolute;
  while (!Directory('${dir.path}/packages/fushi_engine/lib').existsSync()) {
    if (dir.parent.path == dir.path) fail('找不到仓库根：${Directory.current.path}');
    dir = dir.parent;
  }
  return dir;
}

/// 仓库里（app 与各包 `lib/`）所有非生成的 Dart 源码：相对路径 → 去掉整行注释的正文。
Map<String, String> _sources(Directory root) {
  final Map<String, String> out = <String, String>{};
  final List<Directory> libs = <Directory>[
    Directory('${root.path}/fushi/lib'),
    for (final Directory package in Directory(
      '${root.path}/packages',
    ).listSync(followLinks: false).whereType<Directory>())
      Directory('${package.path}/lib'),
  ];
  for (final Directory lib in libs.where((Directory d) => d.existsSync())) {
    for (final File file
        in lib
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()) {
      if (!file.path.endsWith('.dart') || file.path.endsWith('.g.dart')) {
        continue;
      }
      final String path = file.absolute.path
          .substring(root.path.length + 1)
          .replaceAll(r'\', '/');
      out[path] = file.readAsStringSync().replaceAll(
        RegExp(r'^\s*//.*$', multiLine: true),
        '',
      );
    }
  }
  return out;
}

/// `AiChatFailure(` 之后的第一个实参（到同层的逗号或右括号为止）。
String _firstArgument(String source, int start) {
  int depth = 0;
  for (int i = start; i < source.length; i++) {
    final String c = source[i];
    if (c == '(' || c == '{' || c == '[') depth++;
    if (depth == 0 && (c == ')' || c == ',')) {
      return source.substring(start, i).trim();
    }
    if (c == ')' || c == '}' || c == ']') depth--;
  }
  fail('AiChatFailure( 没有配对的右括号');
}

void main() {
  test('短码互不相同，都能按原文查回', () {
    for (final AiFailureCode value in AiFailureCode.values) {
      expect(AiFailureCode.tryParse(value.code), value);
      expect(value.code, isNot(startsWith(kAiHttpFailurePrefix)));
    }
    expect(AiFailureCode.tryParse('http_500'), isNull);
  });

  test('停批与原样重试互斥；没登记的码不停批', () {
    for (final AiFailureCode value in AiFailureCode.values) {
      final AiChatFailure failure = AiChatFailure(value.code);
      expect(failure.stopsBatch, value.stopsBatch, reason: value.code);
      expect(
        failure.stopsBatch && failure.isTransient,
        isFalse,
        reason: value.code,
      );
    }
    expect(aiFailureStopsBatch('http_404'), isFalse);
    expect(aiFailureStopsBatch('code_from_newer_host'), isFalse);
  });

  test('源码里抛出的每个短码都登记在 AiFailureCode', () {
    final Map<String, String> sources = _sources(_repoRoot());
    final RegExp constant = RegExp(
      r"const String (k\w+)\s*=\s*'([^'$]*)';",
      multiLine: true,
    );
    final Map<String, String> constants = <String, String>{
      for (final String source in sources.values)
        for (final RegExpMatch m in constant.allMatches(source))
          m.group(1)!: m.group(2)!,
    };
    final RegExp call = RegExp(r'(?<![\w.])AiChatFailure\(');
    final RegExp piece = RegExp(r"'([^']*)'|\b(k[A-Z]\w*)\b");
    final List<String> problems = <String>[];
    final Set<String> passThroughSeen = <String>{};
    int checked = 0;
    sources.forEach((String path, String source) {
      for (final RegExpMatch m in call.allMatches(source)) {
        final String argument = _firstArgument(source, m.end);
        // 构造函数声明自己。
        if (argument == 'this.message') continue;
        final List<RegExpMatch> pieces = piece.allMatches(argument).toList();
        if (pieces.isEmpty) {
          final String key = '$path: $argument';
          passThroughSeen.add(key);
          if (!_passThrough.contains(key)) {
            problems.add('$key（运行期变量，认不出短码）');
          }
          continue;
        }
        for (final RegExpMatch p in pieces) {
          checked++;
          final String? code = p.group(1) ?? constants[p.group(2)];
          if (code != null &&
              (code.startsWith(kAiHttpFailurePrefix) ||
                  AiFailureCode.tryParse(code) != null)) {
            continue;
          }
          problems.add('$path: ${p.group(0)}');
        }
      }
    });
    expect(
      problems,
      isEmpty,
      reason: '在 packages/fushi_engine/lib/ai/ai_failure_code.dart 登记这些短码',
    );
    expect(passThroughSeen, _passThrough, reason: '放行清单里有已经不存在的条目');
    // 扫描器真的扫到了东西。
    expect(checked, greaterThan(40));
  });
}
