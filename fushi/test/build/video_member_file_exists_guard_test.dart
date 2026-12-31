// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/**
// tests-for-changes: packages/fushi_server/lib/**

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';

/// 语料路径（相对 `fushi/`）→ 仓库相对路径（登记表的键）。
String _repoRel(String corpusPath) => corpusPath.startsWith('../')
    ? corpusPath.substring(3)
    : 'fushi/$corpusPath';

/// 视频库路径的「文件在不在」只许走 `video_member_file.dart` 的两个入口。
///
/// 库里的 `videoPath` 不全是真实媒体文件：DVD 标题是虚拟路径
/// `<盘根>/VIDEO_TS/TITLE_nn.dvdtitle`（盘根可以是 `.iso`），裸
/// `File(videoPath).existsSync()` 对它恒为「不存在」——要么把仍在盘上的条目当成丢了
/// （搬家 / 离线判据），要么把「没有媒体字节」报成「文件丢失」（上传 / 备份）。根因修
/// 法是一个引擎侧入口：`videoMemberExists*`（这一条还在不在）与
/// `hasLocalMediaFile*`（有没有可直接读的媒体文件）与 `videoPathFileExists*`（这个路径
/// 本身是不是一个文件：打包 / 放 sidecar）。
///
/// 本守卫扫 app / 引擎 / 服务端的 `lib/`，对 `File(<…videoPath>)` 后接 `.exists` /
/// `.existsSync`（同一表达式，或先赋给局部变量再判）的写法报错。外部传进来的任意文件
/// 路径（命令行 / 文件关联参数，不是库路径）在 [_allowed] 里逐条登记理由。
const Map<String, String> _allowed = <String, String>{
  'packages/fushi_engine/lib/media/video/video_member_file.dart':
      '入口实现本身（先换成盘上真实文件 / 先排除无媒体字节的路径，再判 exists）',
  'fushi/lib/app_main.dart': '文件关联 / 命令行转交的任意候选路径（不是库路径），先确认文件在再决定入库',
  'packages/fushi_server/lib/src/commands/subs_commands.dart':
      'CLI `subs download --to <video>`：用户在命令行给的文件路径，不是库路径',
};

CompilationUnit _parseDartOrSnippet(String source) {
  final ParseStringResult direct = parseString(
    content: source,
    throwIfDiagnostics: false,
  );
  if (direct.errors.isEmpty) return direct.unit;
  final ParseStringResult wrapped = parseString(
    content: 'Future<void> _snippet() async {\n$source\n}',
    throwIfDiagnostics: false,
  );
  return wrapped.errors.length < direct.errors.length
      ? wrapped.unit
      : direct.unit;
}

bool _endsWithVideoPath(String name) =>
    name.endsWith('videoPath') || name.endsWith('VideoPath');

bool _isVideoPathExpression(Expression expr) {
  final Expression x = expr.unParenthesized;
  return switch (x) {
    PostfixExpression(operator: Token(lexeme: '!')) => _isVideoPathExpression(
      x.operand,
    ),
    SimpleIdentifier() => _endsWithVideoPath(x.name),
    PrefixedIdentifier() => _endsWithVideoPath(x.identifier.name),
    PropertyAccess() => _endsWithVideoPath(x.propertyName.name),
    _ => false,
  };
}

/// 若 [expr] 是 `File(<单个位置实参>)` 构造调用（含带导入前缀的 `io.File(...)`），返回
/// 那个路径实参表达式；否则返回 null。
Expression? _fileConstructorArg(Expression? expr) {
  if (expr == null) return null;
  final Expression x = expr.unParenthesized;
  final ArgumentList? args = switch (x) {
    MethodInvocation() when x.methodName.name == 'File' => x.argumentList,
    InstanceCreationExpression()
        when constructedNameOf(x) == (type: 'File', constructor: null) =>
      x.argumentList,
    _ => null,
  };
  if (args == null || args.arguments.length != 1) return null;
  final Argument only = args.arguments.single;
  if (only is NamedArgument) return null;
  return only.argumentExpression;
}

bool _isFileOfVideoPath(Expression? expr) {
  final Expression? arg = _fileConstructorArg(expr);
  return arg != null && _isVideoPathExpression(arg);
}

/// 判「在不在」的调用：`exists` / `stat`（含 Sync）——stat 也是在判存在，对虚拟成员
/// 路径同样恒为不存在。
bool _isExistsCall(MethodInvocation call) => const <String>{
  'exists',
  'existsSync',
  'stat',
  'statSync',
}.contains(call.methodName.name);

List<String> findBareVideoPathExistsChecks(String source) {
  if (!source.contains('videoPath') && !source.contains('VideoPath')) {
    return const <String>[];
  }
  final CompilationUnit unit = _parseDartOrSnippet(source);
  final List<String> hits = <String>[];
  for (final MethodInvocation call in nodesOf<MethodInvocation>(unit)) {
    if (_isExistsCall(call) && _isFileOfVideoPath(receiverOf(call))) {
      hits.add(call.toSource());
    }
  }
  for (final VariableDeclaration v in nodesOf<VariableDeclaration>(unit)) {
    if (!_isFileOfVideoPath(v.initializer)) continue;
    final String name = v.name.lexeme;
    final AstNode scope =
        v.thisOrAncestorOfType<Block>() ??
        v.thisOrAncestorOfType<FunctionBody>() ??
        unit;
    for (final MethodInvocation call in nodesOf<MethodInvocation>(scope)) {
      if (call.offset <= v.end || !_isExistsCall(call)) continue;
      final Expression? recv = receiverOf(call)?.unParenthesized;
      final Expression? base = switch (recv) {
        PostfixExpression(operator: Token(lexeme: '!')) => recv.operand,
        _ => recv,
      };
      if (base is SimpleIdentifier && base.name == name) {
        hits.add('${v.toSource()}; … ${call.toSource()}');
        break;
      }
    }
  }
  return hits;
}

/// 判真之后往下这么多字符内（同一个函数体的量级）不许出现 `File(<同一表达式>)`。
const int _byteReadWindow = 1500;

/// 在 `hasLocalMediaFile*`（能经 ffmpeg / 原生读到媒体）判真之后，又对同一路径
/// `File(...)` 按字节读的写法。蓝光分集是虚拟路径、整卷 `.mpls` 只是索引，这样读
/// 会抛 PathNotFoundException 或读到几百字节的索引；按字节读要先过
/// `hasLocalSingleMediaFile*`。
List<String> findByteReadsAfterMediaCheck(String source) {
  if (!source.contains('hasLocalMediaFile')) return const <String>[];
  final CompilationUnit unit = _parseDartOrSnippet(source);
  final List<String> hits = <String>[];
  for (final MethodInvocation check in nodesOf<MethodInvocation>(unit)) {
    final String name = check.methodName.name;
    if (name != 'hasLocalMediaFile' && name != 'hasLocalMediaFileSync') {
      continue;
    }
    if (check.argumentList.arguments.length != 1) continue;
    final Argument first = check.argumentList.arguments.single;
    if (first is NamedArgument) continue;
    final String exprCode = normalizeCode(first.argumentExpression.toSource());
    // 取最外层函数体：判真写在闭包里、读字节写在闭包外的也要认。
    AstNode scope = unit;
    for (AstNode? p = check.parent; p != null; p = p.parent) {
      if (p is FunctionBody) scope = p;
    }
    for (final Expression candidate in nodesOf<Expression>(scope)) {
      if (candidate.offset <= check.end ||
          candidate.offset - check.end > _byteReadWindow) {
        continue;
      }
      final Expression? fileArg = _fileConstructorArg(candidate);
      if (fileArg != null && normalizeCode(fileArg.toSource()) == exprCode) {
        hits.add('${check.toSource()} … ${candidate.toSource()}');
        break;
      }
    }
  }
  return hits;
}

void main() {
  test('判据本身：判真后对同一路径 File(...) 认得出，换了谓词 / 换了路径 / 注释不算', () {
    expect(
      findByteReadsAfterMediaCheck(
        'if (!await hasLocalMediaFile(v.videoPath)) return;\n'
        'final File file = File(v.videoPath);\nawait file.length();',
      ),
      hasLength(1),
    );
    expect(
      findByteReadsAfterMediaCheck(
        'final bool ok = await run(() => hasLocalMediaFile(path));\n'
        'if (ok) await io.File(path).length();',
      ),
      hasLength(1),
    );
    expect(
      findByteReadsAfterMediaCheck(
        'final int n = hasLocalMediaFileSync(videoPath)\n'
        '    ? File(videoPath).lengthSync() : 0;',
      ),
      hasLength(1),
    );
    expect(
      findByteReadsAfterMediaCheck(
        'if (!await hasLocalSingleMediaFile(videoPath)) return;\n'
        'final File file = File(videoPath);\n'
        'if (!await hasLocalMediaFile(videoPath)) return;\n'
        'final File frame = File(produced);\n'
        '// 反例：hasLocalMediaFile(videoPath) 之后 File(videoPath).length()',
      ),
      isEmpty,
    );
    // 判真之后对同一路径再问别的判据（函数名以 File 结尾）不是按字节读。
    expect(
      findByteReadsAfterMediaCheck(
        'if (!await hasLocalMediaFile(path)) {\n'
        '  reason = lacksLocalMediaFile(path);\n'
        '}\n'
        'if (await hasLocalMediaFile(videoPath)) {}\n'
        'if (!await hasLocalMediaFile(videoPath)) throw x;',
      ),
      isEmpty,
    );
  });

  test('判「能经 ffmpeg 读到」之后不对同一路径按字节读（要读字节用 hasLocalSingleMediaFile*）', () {
    int scanned = 0;
    final Map<String, List<String>> offenders = <String, List<String>>{};
    for (final SourceFile src in <SourceFile>[
      for (final String corpusRoot in <String>[
        'lib',
        '../packages/fushi_engine/lib',
        '../packages/fushi_server/lib',
      ])
        ...dartSourcesUnder(corpusRoot),
    ]) {
      scanned++;
      final List<String> hits = findByteReadsAfterMediaCheck(src.text);
      if (hits.isEmpty) continue;
      offenders[_repoRel(src.path)] = hits;
    }
    expectScanScale(
      scanned,
      what: 'app / 引擎 / 服务端 lib 下的 .dart 文件',
      atLeast: 2000,
      measured: 2538,
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'hasLocalMediaFile* 只说明本机能经 ffmpeg / 原生解码器读到媒体：蓝光分集是虚拟'
          '路径、整卷 .mpls 只是索引，判真后 File(同一路径) 读字节会抛异常或读错。按字节'
          '读（上传、指纹、按长度定身份）改用 hasLocalSingleMediaFile*'
          '（packages/fushi_engine/lib/media/video/video_member_file.dart）。',
    );
  });

  test('判据本身：直接写法与先赋值再判的写法都认得出，注释与入口函数不算', () {
    expect(
      findBareVideoPathExistsChecks(
        'if (!File(row.videoPath).existsSync()) {}',
      ),
      hasLength(1),
    );
    expect(
      findBareVideoPathExistsChecks('io.File(row.videoPath!).exists();'),
      hasLength(1),
    );
    expect(
      findBareVideoPathExistsChecks(
        'final File f = File(v.videoPath);\n  if (!await f.exists()) return;',
      ),
      hasLength(1),
    );
    // stat 也是判存在（BUG-6973）。
    expect(
      findBareVideoPathExistsChecks('await File(videoPath).stat();'),
      hasLength(1),
    );
    expect(
      findBareVideoPathExistsChecks(
        '// 反例：File(videoPath).existsSync()\n'
        'if (!hasLocalMediaFileSync(videoPath)) return;\n'
        'final File f = File(videoPath);\nawait f.length();',
      ),
      isEmpty,
    );
  });

  test('库路径的存在性判断一律走 video_member_file.dart 的入口', () {
    int scanned = 0;
    final Map<String, List<String>> offenders = <String, List<String>>{};
    final Set<String> allowedSeen = <String>{};
    for (final SourceFile src in <SourceFile>[
      for (final String corpusRoot in <String>[
        'lib',
        '../packages/fushi_engine/lib',
        '../packages/fushi_server/lib',
      ])
        ...dartSourcesUnder(corpusRoot),
    ]) {
      scanned++;
      final List<String> hits = findBareVideoPathExistsChecks(src.text);
      if (hits.isEmpty) continue;
      final String rel = _repoRel(src.path);
      if (_allowed.containsKey(rel)) {
        allowedSeen.add(rel);
        continue;
      }
      offenders[rel] = hits;
    }
    expectScanScale(
      scanned,
      what: 'app / 引擎 / 服务端 lib 下的 .dart 文件',
      atLeast: 2000,
      measured: 2538,
    );
    expect(
      offenders,
      isEmpty,
      reason:
          '库路径（videoPath）的「文件在不在」不能裸调 File(...).exists*：DVD 标题是虚拟路径，'
          '裸判恒为不存在。「这一条还在不在」用 videoMemberExists*，「有没有可读的媒体文件」'
          '用 hasLocalMediaFile*，「这个路径本身是不是文件」用 videoPathFileExists*（packages/fushi_engine/lib/media/video/video_member_file.dart）。',
    );
    expect(
      allowedSeen,
      _allowed.keys.toSet(),
      reason: '白名单里有已经不再命中的条目：删掉它，别让豁免悄悄变宽',
    );
  });
}
