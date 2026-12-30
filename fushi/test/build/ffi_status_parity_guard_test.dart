// tests-for-changes: fushi/lib/**
// tests-for-changes: native/*
// tests-for-changes: native/*/src/**
// tests-for-changes: packages/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: native/*/*

import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/dart_decl_ast.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_corpus_ast.dart';
import '../helpers/source_mask.dart';

/// 语料路径（相对 `fushi/`）→ 相对仓库根的路径（`packages/…` / `fushi/lib/…`）。
String _repoRel(String corpusPath) => corpusPath.startsWith('../')
    ? corpusPath.substring('../'.length)
    : 'fushi/$corpusPath';

bool _startsWithNumericLiteral(Expression expr) => switch (expr) {
  IntegerLiteral() => true,
  DoubleLiteral() => true,
  ParenthesizedExpression(:final Expression expression) =>
    _startsWithNumericLiteral(expression),
  BinaryExpression(:final Expression leftOperand) => _startsWithNumericLiteral(
    leftOperand,
  ),
  _ => false,
};

/// 源码里写了负号的数值。超过 int64 的十六进制字面量（FNV 偏移基 `0xcbf29ce484222325`）
/// 解析出的 `value` 会回绕成负数，那不是「负数返回码」，所以只认前置 `-`，不看值。
bool _isNegativeNumericConst(Expression? expr) => switch (expr) {
  PrefixExpression(:final Token operator, :final Expression operand) =>
    operator.lexeme == '-' && _startsWithNumericLiteral(operand),
  BinaryExpression(:final Expression leftOperand) => _isNegativeNumericConst(
    leftOperand,
  ),
  _ => false,
};

bool _isIntType(TypeAnnotation? type) =>
    type is NamedType && type.name.lexeme == 'int';

/// 按语法树提取 Dart 源码里的负数 `const` 声明名：
/// - [includeAllConsts] 为真（FFI 绑定包）：所有无类型标注或标注为 `int` 的负数 `const`
///   （顶层、字段、局部都算）；
/// - 否则：所有 `static const int x = -...` 字段。
List<String> _negativeDartConstNames(
  CompilationUnit unit, {
  required bool includeAllConsts,
}) {
  final List<String> names = <String>[];
  if (includeAllConsts) {
    for (final VariableDeclarationList list in nodesOf<VariableDeclarationList>(
      unit,
    )) {
      if (!list.isConst) continue;
      if (list.type != null && !_isIntType(list.type)) continue;
      for (final VariableDeclaration v in list.variables) {
        if (_isNegativeNumericConst(v.initializer)) {
          names.add(v.name.lexeme);
        }
      }
    }
    return names;
  }
  for (final FieldDeclaration f in nodesOf<FieldDeclaration>(unit)) {
    if (!f.isStatic || !f.fields.isConst || !_isIntType(f.fields.type)) {
      continue;
    }
    for (final VariableDeclaration v in f.fields.variables) {
      if (_isNegativeNumericConst(v.initializer)) {
        names.add(v.name.lexeme);
      }
    }
  }
  return names;
}

/// 守卫：原生返回码全库只有一套。
///
/// - Rust 侧公共段只在 `native/fushi_ffi_core/src/lib.rs` 的 `status` 模块定义；各 crate 要么整个
///   `pub use fushi_ffi_core::status`，要么在 `pub mod status` 里用 `fushi_ffi_core::crate_status!` 声明
///   落在自己号段（`ranges`）里的专属码：码与它的 kind（`<p>_last_error` 的 `kind`）写在一起，同一个码永远
///   是同一个 kind，调用点不手写 kind；不再「同一个 -4 在两个库里是两回事」（审计 rust-ffi-core-crate）。
/// - Dart 侧只有 `packages/fushi_ffi_view/lib/src/native_call.dart` 的 `FfiStatus` 一份，逐项与 Rust 对齐：
///   公共码同名（`NULL_ARGUMENT` ↔ `nullArgument`），专属码带 crate 前缀（fushi_music 的 `NOT_FOUND` ↔
///   `musicNotFound`）。
/// - 状态码不靠「模块名叫 status」才被看见：Rust 侧 `native/*/src` 里任何 `const X: i32 = -N`（含 `= -(N)`）
///   都必须定义在 `pub mod status` 里（落在本 crate 号段内）；Dart 侧 `packages/*/lib`、`fushi/lib` 里任何
///   `static const int x = -N`，以及 FFI 绑定包（pubspec 依赖 fushi_ffi_view 的包）里任何负数 `const`（顶层、
///   局部都算）都必须是 `FfiStatus` 的项；不是返回码的负数哨兵与还没并进来的旧码只许出现在下面两份白名单里，
///   白名单只减不增（审计 rust-ffi-core-crate 复审：compute 的 `-20` 一码四义）。
/// - 处理返回码的 Dart 文件（引用了 `FfiStatus` / `NativeCalls` 的）里不许拿负数字面量比较或做模式匹配
///   （`== -401`、`-401 =>`、`case -401`）：返回码只经 `FfiStatus` 的名字出现。
void main() {
  final String repo = p.normalize(p.absolute('..'));
  String read(String rel) => File(p.join(repo, rel)).readAsStringSync();

  final RegExp rustConst = RegExp(r'pub const ([A-Z_0-9]+): i32 = (-?\d+);');
  final RegExp anyRustNegative = RegExp(
    r'\bconst ([A-Z_0-9]+)\s*:\s*i32\s*=\s*-\s*\(?\s*(?:\d|0x)',
  );

  /// `crate_status!` 里的一项：`NAME = -N => "kind";`。
  final RegExp crateStatusEntry = RegExp(
    r'^\s*([A-Z_0-9]+)\s*=\s*(-?\d+)\s*=>\s*"([^"]*)"\s*;',
    multiLine: true,
  );

  /// FFI 绑定包：pubspec 依赖 fushi_ffi_view 的包（能看见 FfiStatus 的包）。
  final Set<String> bindingPackages = <String>{
    for (final Directory pkg in Directory(
      p.join(repo, 'packages'),
    ).listSync().whereType<Directory>())
      if (File(p.join(pkg.path, 'pubspec.yaml')).existsSync() &&
          File(
            p.join(pkg.path, 'pubspec.yaml'),
          ).readAsStringSync().contains('fushi_ffi_view'))
        'packages/${p.basename(pkg.path)}/',
  };

  /// 不是返回码的负数常量（哨兵 / 输入取值），与还没并进号段的旧返回码（各带 BUG 号）。只减不增。
  const Map<String, String> rustAllowlist = <String, String>{
    'native/fushi_compute/src/pano.rs:TARGET_PAGE': '批次表里的页号哨兵，不是返回码',
    'native/fushi_rwkv/src/lib.rs:FRWKV_PRECISION_DEFAULT':
        '精度参数的「用默认」取值，不是返回码',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_ERROR': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_BAD_ARGUMENT': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_NO_SPACE': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_NOT_MIGRATED': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_MIGRATING': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_LEGACY_UNMIGRATED': 'BUG-5680',
    'native/fushi_fsrs/src/store/ffi.rs:STORE_PANIC': 'BUG-5680',
    'native/fushi_web_core/src/adblock/mod.rs:CHECK_ERROR': 'BUG-5681',
  };
  const Map<String, String> dartAllowlist = <String, String>{
    'packages/fushi_compute/lib/src/pano/fushi_compute_pano.dart:targetPage':
        '页号哨兵（对应 Rust TARGET_PAGE）',
    'packages/fushi_core/lib/src/utils/process_directory_lock.dart:_invalidHandle':
        'Win32 INVALID_HANDLE_VALUE',
    'packages/fushi_engine/lib/media/torrent/anime_download_config.dart:activeLimitUnlimited':
        '配置取值：不限',
    'packages/fushi_engine/lib/media/torrent/anti_leech.dart:_permanentBan':
        '封禁时长哨兵',
    'packages/fushi_engine/lib/platform/desktop/windows_process_query.dart:_invalidHandleValue':
        'Win32 INVALID_HANDLE_VALUE',
    'packages/fushi_torrent/lib/src/embedded_torrent_engine.dart:_htTrackersPrivate':
        'C++ fushi_torrent 的 ht_add_trackers 专属结果码 HT_TRACKERS_PRIVATE（C++ 模块不走 Rust FfiStatus，只对 FtAddTrackersResult 一处映射）',
    'packages/fushi_torrent/lib/src/embedded_torrent_engine.dart:_htTrackersDeferred':
        'C++ fushi_torrent 的 ht_add_trackers 专属结果码 HT_TRACKERS_DEFERRED（同上）',
    'packages/fushi_srs/lib/src/store/srs_core.dart:statusCode':
        'BUG-5680（STORE_*）',
    'packages/fushi_srs/lib/src/store/srs_core.dart:_noneI64': 'i64 的「无」哨兵',
    'packages/fushi_srs/lib/src/valid_logs.dart:_noneI64': 'i64 的「无」哨兵',
    'packages/fushi_srs/lib/src/history_kernel.dart:_none': 'i64 的「无」哨兵',
    'packages/fushi_srs/lib/src/register_kernel.dart:_none': 'i64 的「无」哨兵',
    'packages/fushi_engine/lib/srs/srs_browse.dart:none': 'i64 的「无」哨兵',
    'packages/fushi_engine/lib/srs/apkg/srs_revlog_dataset.dart:_int32Min':
        'protobuf int32 字段的值域下界（.revlog 编码钳值）',
    'packages/fushi_engine/lib/srs/srs_projections.dart:_none': 'i64 的「无」哨兵',
    'packages/fushi_engine/lib/srs/srs_remote_store.dart:kSrsRemoteDeviceOffsetMinMin':
        '时区偏移下限（分钟）',
    'packages/fushi_engine/lib/epub/epub_book.dart:kEpubCoverChapterIndex':
        '封面章节下标哨兵',
    'packages/fushi_engine/lib/media/audio_cd/windows_audio_cd_drive.dart:_invalidHandle':
        'Win32 INVALID_HANDLE_VALUE',
    'packages/fushi_engine/lib/media/tracking/media_tracking_repository.dart:kTrackingSentProgressLegacy':
        '进度取值哨兵',
    'packages/fushi_engine/lib/media/video/ffmpeg_backend.dart:_windowsStatusInvalidImageFormatSigned':
        'Windows 进程退出码 STATUS_INVALID_IMAGE_FORMAT',
    'packages/fushi_rwkv/lib/src/rwkv_native.dart:kRwkvFloorEmpty':
        'i64 的「无」哨兵',
    'packages/fushi_server/lib/src/ctl/admin_client.dart:kCtlUsageErrorStatus':
        'ctl HTTP 用法错误的退出状态，不是原生返回码',
    'fushi/lib/src/media/manga/reader/manga_read_aloud_controller.dart:_kLastOfPage':
        '页内位置哨兵',
    'fushi/lib/src/media/video/video_asbplayer_config.dart:kDoubleTapSubtitle':
        '配置取值',
    'fushi/lib/src/mining/advanced_mining/advanced_mining_controller.dart:kWordAudioOmitted':
        '取值哨兵',
    'fushi/lib/src/mining/galgame_play_tracker.dart:_invalidHandleValue':
        'Win32 INVALID_HANDLE_VALUE',
    'fushi/lib/src/models/preferences_repository.dart:floatingLyricColorFollowTheme':
        '偏好取值：跟随主题',
  };

  /// [source] 里 `FfiStatus` 类的全部 `static const int name = <整数>;` 字段（按语法树取：
  /// 注释掉的诱饵不算，初值必须就是一个整数字面量；同文件别的类——如 NativeCalls 的
  /// 号段边界 `_crateRangeTop`——不是返回码，不算）。
  Map<String, int> dartStaticInts(String source) => <String, int>{
    for (final FieldDeclaration f in nodesOf<FieldDeclaration>(
      nodesOf<ClassDeclaration>(DartSource(source).unit).singleWhere(
        (ClassDeclaration c) => c.namePart.typeName.lexeme == 'FfiStatus',
      ),
    ))
      if (f.isStatic && f.fields.isConst && f.fields.type?.toSource() == 'int')
        for (final VariableDeclaration v in f.fields.variables)
          if (int.tryParse(v.initializer?.toSource().replaceAll(' ', '') ?? '')
              case final int value)
            v.name.lexeme: value,
  };

  String camel(String screaming) {
    final List<String> parts = screaming.toLowerCase().split('_');
    return parts.first +
        parts
            .skip(1)
            .map((String w) => w[0].toUpperCase() + w.substring(1))
            .join();
  }

  /// `pub mod <name> { ... }` 的正文（花括号配平）。
  String? module(String src, String name) {
    final int start = src.indexOf('pub mod $name {');
    if (start < 0) return null;
    int depth = 0;
    for (int i = src.indexOf('{', start); i < src.length; i++) {
      if (src[i] == '{') depth++;
      if (src[i] == '}' && --depth == 0) return src.substring(start, i + 1);
    }
    return null;
  }

  final String core = read('native/fushi_ffi_core/src/lib.rs');
  final Map<String, int> common = <String, int>{
    for (final RegExpMatch m in rustConst.allMatches(module(core, 'status')!))
      m[1]!: int.parse(m[2]!),
  };
  final Map<String, (int, int)> ranges = <String, (int, int)>{
    for (final RegExpMatch m in RegExp(
      r'pub const ([A-Z_]+): \(i32, i32\) = \((-?\d+), (-?\d+)\);',
    ).allMatches(module(core, 'ranges')!))
      m[1]!.toLowerCase(): (int.parse(m[2]!), int.parse(m[3]!)),
  };
  final Map<String, int> dart = <String, int>{
    ...dartStaticInts(read('packages/fushi_ffi_view/lib/src/native_call.dart')),
  };

  test('公共段：Rust 与 Dart FfiStatus 逐项一致', () {
    expect(common, isNotEmpty);
    for (final MapEntry<String, int> e in common.entries) {
      expect(dart[camel(e.key)], e.value, reason: 'FfiStatus.${camel(e.key)}');
    }
  });

  test('各 crate 的 status 模块只复用公共段，专属码在自己号段里且 Dart 有对应项', () {
    final Set<String> expectedDart = <String>{
      for (final String k in common.keys) camel(k),
    };
    for (final Directory dir in Directory(
      p.join(repo, 'native'),
    ).listSync().whereType<Directory>()) {
      final String crate = p.basename(dir.path);
      if (crate == 'fushi_ffi_core') continue;
      final Directory src = Directory(p.join(dir.path, 'src'));
      if (!src.existsSync()) continue;
      for (final File f in src.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.rs')) continue;
        final String? status = module(f.readAsStringSync(), 'status');
        if (status == null) continue;
        final String rel = p.relative(f.path, from: repo);
        final String short = crate.replaceFirst('fushi_', '');
        expect(
          status,
          contains('fushi_ffi_core::crate_status!'),
          reason:
              '$rel：专属码用 `fushi_ffi_core::crate_status! { range: ${short.toUpperCase()}; '
              'NAME = -N => "kind"; }` 声明（码与 kind 写在一起），没有专属码的整个换成 '
              '`pub use fushi_ffi_core::status;`',
        );
        expect(
          rustConst.allMatches(status).map((RegExpMatch m) => m[1]),
          isEmpty,
          reason:
              '$rel：status 模块里不手写 `pub const X: i32`，一律进 crate_status!（kind 跟着码走）',
        );
        final Set<String> kinds = <String>{};
        for (final RegExpMatch m in crateStatusEntry.allMatches(status)) {
          final int code = int.parse(m[2]!);
          expect(
            RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(m[3]!),
            isTrue,
            reason: '$rel：${m[1]} 的 kind「${m[3]}」要是 snake_case',
          );
          expect(
            kinds.add(m[3]!),
            isTrue,
            reason: '$rel：kind「${m[3]}」重复，一个 kind 只对应一个码',
          );
          final (int, int)? range = ranges[short];
          expect(
            range,
            isNotNull,
            reason: '$rel：$crate 有专属码，先在 fushi_ffi_core::ranges 领号段',
          );
          expect(
            code >= range!.$1 && code <= range.$2,
            isTrue,
            reason: '$rel：${m[1]} = $code 不在 $crate 的号段 $range 里',
          );
          final String name = short + camel(m[1]!).replaceRange(0, 1, m[1]![0]);
          expect(dart[name], code, reason: 'FfiStatus.$name 缺失或与 $rel 不符');
          expectedDart.add(name);
        }
      }
    }
    expect(
      dart.keys.toSet(),
      expectedDart,
      reason: 'FfiStatus 的项要么是公共码，要么对应某个 crate 的专属码（多出来的删掉）',
    );
  });

  test('Rust：负数 i32 常量只在 status 模块里（白名单除外，只减不增）', () {
    final List<String> stray = <String>[];
    final Set<String> seen = <String>{};
    for (final Directory dir in Directory(
      p.join(repo, 'native'),
    ).listSync().whereType<Directory>()) {
      final Directory src = Directory(p.join(dir.path, 'src'));
      if (!src.existsSync()) continue;
      for (final File f in src.listSync(recursive: true).whereType<File>()) {
        if (!f.path.endsWith('.rs')) continue;
        final String rel = p.relative(f.path, from: repo).replaceAll(r'\', '/');
        String text = f.readAsStringSync();
        // status 模块里的常量由上面两条测试核对；先挖掉，剩下的都不该是负数 i32。
        for (
          String? m = module(text, 'status');
          m != null;
          m = module(text, 'status')
        ) {
          text = text.replaceFirst(m, '');
        }
        for (final RegExpMatch m in anyRustNegative.allMatches(text)) {
          final String key = '$rel:${m[1]}';
          if (rustAllowlist.containsKey(key)) {
            seen.add(key);
          } else {
            stray.add(key);
          }
        }
      }
    }
    expect(
      stray,
      isEmpty,
      reason:
          '负数 i32 常量要么是返回码（挪进本 crate 的 `pub mod status`、取自己号段，Dart 并进 FfiStatus），'
          '要么不是返回码（确实是哨兵时登记进 rustAllowlist 并写明）',
    );
    expect(
      rustAllowlist.keys.toSet().difference(seen),
      isEmpty,
      reason: '白名单里的项已经不存在了，删掉（只减不增）',
    );
  });

  test('Dart：负数常量只在 FfiStatus 里（白名单除外，只减不增）', () {
    final List<String> stray = <String>[];
    final Set<String> seen = <String>{};
    for (final SourceFile f in productDartSources()) {
      final String rel = _repoRel(f.path);
      if (rel == 'packages/fushi_ffi_view/lib/src/native_call.dart') continue;
      if (!f.text.contains('const') || !f.text.contains('-')) continue;
      final bool isBinding = bindingPackages.any(rel.startsWith);
      for (final String name in _negativeDartConstNames(
        f.unit,
        includeAllConsts: isBinding,
      )) {
        final String key = '$rel:$name';
        if (dartAllowlist.containsKey(key)) {
          seen.add(key);
        } else {
          stray.add(key);
        }
      }
    }
    expect(
      stray,
      isEmpty,
      reason:
          '原生返回码统一用 FfiStatus（专属码加 crate 前缀）；确实不是返回码的哨兵登记进 dartAllowlist 并写明',
    );
    expect(
      dartAllowlist.keys.toSet().difference(seen),
      isEmpty,
      reason: '白名单里的项已经不存在了，删掉（只减不增）',
    );
  });

  test('Dart 负数字面量判定式自检：比较任一侧、模式、交给异常 / 报错入口都认得出，减法不误报', () {
    const List<String> uses = <String>[
      'if (status == -5) throw x;',
      'if (-6 == status) throw x;',
      'if (-(6) != rc) return;',
      'if (rc < -400) return;',
      'if (-0x10 >= code) return;',
      'return -401 == status;',
      '  -401 => FfcArchiveFailure.wrongPassword,',
      'case -401:',
      'x(-3 != rc);',
      'final bool b = -3 > rc;',
      // dart format 在比较运算符处折行：扫描按语句拼回一段。
      'if (status ==\n      -6) {\n  throw x;\n}',
      'if (-6\n    != rc) return;',
      // switch 表达式的第二个及以后的分支（同一段里前面是逗号）。
      'return switch (status) {\n  FfiStatus.ok => a,\n  -402 => b,\n};',
      // 负数字面量当返回码交给异常 / 报错入口。
      'throw b.error(-1);',
      'throw RwkvNativeException(-4, message);',
      'IsolateReply.sendError(port, 0, RwkvNativeException(\n  -4,\n  m,\n), s);',
      'calls.check(-2);',
      'throw NativeLibraryError(-(3));',
    ];
    const List<String> fine = <String>[
      'throw b.error(FfiStatus.rwkvData);',
      'final Offset o = Offset(-1, 0);',
      'throw RwkvNativeException(code - 1, m);',
      'if (a - 6 == b) return;',
      'final int x = -6;',
      'if (status == FfiStatus.ioError) return;',
      'List<int> xs = <int>[-1];',
      'if (i > 0) return;',
      'final int a = b -\n    6 == c ? 1 : 2;',
      "final String s = 'status == -6';",
      '// if (status == -6) throw x;',
    ];
    bool flagged(String source) => dartStatements(
      source,
    ).any((SourceStatement s) => _usesNegativeLiteral(s.code));
    for (final String source in uses) {
      expect(flagged(source), isTrue, reason: source);
    }
    for (final String source in fine) {
      expect(flagged(source), isFalse, reason: source);
    }
  });

  test('Dart：处理返回码的文件里不拿负数字面量比较 / 做模式 / 当返回码交给异常', () {
    final List<String> stray = <String>[];
    for (final String root in productSourceRoots()) {
      final List<SourceFile> files = dartSourcesUnder(root);
      // 接了 ffi_exports! 的库的绑定包（spec 声明 exportsPrefix）：整个包都算处理返回码。
      final bool bindingPackage = files.any(
        (SourceFile f) => RegExp(r"exportsPrefix:\s*'").hasMatch(f.text),
      );
      for (final SourceFile f in files) {
        final String rel = _repoRel(f.path);
        if (rel == 'packages/fushi_ffi_view/lib/src/native_call.dart') continue;
        // 按语句查：`dart format` 在比较运算符处折行（`status ==\n    -6`）照样拼回一段。
        final List<SourceStatement> statements = dartStatements(f.text);
        final bool handlesStatus =
            bindingPackage ||
            statements.any(
              (SourceStatement s) =>
                  RegExp(r'\b(?:FfiStatus|NativeCalls)\b').hasMatch(s.code),
            );
        if (!handlesStatus) continue;
        for (final SourceStatement s in statements) {
          if (_usesNegativeLiteral(s.code)) stray.add('$rel:${s.line}');
        }
      }
    }
    expect(
      stray,
      isEmpty,
      reason:
          '返回码只经 FfiStatus 的名字比较 / 匹配（`FfiStatus.computeArchiveWrongPassword =>`），不写裸负数',
    );
  });

  test('Dart 侧没有别的返回码镜像', () {
    final List<String> mirrors = <String>[];
    final RegExp mirror = RegExp(
      r'abstract final class \w*Status\s*\{[^}]*static const int ok = 0;',
    );
    // app 的 lib 走共享语料；`packages` 整层（含 example / 平台工程）保持原扫描面。
    for (final SourceFile f in dartSourcesUnder('lib')) {
      final String rel = _repoRel(f.path);
      if (mirror.hasMatch(f.text)) mirrors.add(rel);
    }
    for (final File f in Directory(
      p.join(repo, 'packages'),
    ).listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final String rel = p.relative(f.path, from: repo).replaceAll(r'\', '/');
      if (rel == 'packages/fushi_ffi_view/lib/src/native_call.dart') continue;
      if (mirror.hasMatch(f.readAsStringSync())) mirrors.add(rel);
    }
    expect(
      mirrors,
      isEmpty,
      reason: '返回码统一用 package:fushi_ffi_view/native_call.dart 的 FfiStatus',
    );
  });
}

/// 负数字面量（`-5`、`-(5)`、`-0x10`）。
const String _negativeLiteral = r'-\s*\(?\s*(?:\d|0x)[\w]*\s*\)?';

/// 比较运算符（不含 `=>`、`>>`、`<<`、`->`）。
const String _comparison =
    r'(?:==|!=|<=|>=|(?<![<=-])<(?![<=])|(?<![>=-])>(?![>=]))';

/// 拿负数字面量比较（比较运算符任一侧）、做模式（`-4 =>`、`, -4 =>`、`-4 ||`、`case -4`），或当返回码
/// 交给异常 / 报错入口（`XxxException(-4, …)`、`XxxError(-1)`、`.error(-1)`、`.check(-2)`、`.failure(-3)`
/// 的第一个实参）。左侧只认一元负号（前面是语句开头、括号、逗号、运算符或 `return`），`a - 6 == b` 这种
/// 减法不算。[statement] 是 [dartStatements] 切出的一段（注释、字符串已掩掉，折行已拼回）。
bool _usesNegativeLiteral(String statement) =>
    _negativeLiteralUse.hasMatch(statement);

final RegExp _negativeLiteralUse = RegExp(
  <String>[
    '$_comparison\\s*$_negativeLiteral',
    '(?:^|[(\\[{,;:?!&|=]|\\breturn\\b)\\s*$_negativeLiteral\\s*$_comparison',
    '(?:^|,)\\s*$_negativeLiteral\\s*(?:=>|\\|\\||&&|:)',
    '\\bcase\\s+$_negativeLiteral',
    // rwkv_sched 合 develop 后留下的 `RwkvNativeException(-4, …)`：FfiStatus 统一后 -4 从 panic 变成了
    // bufferTooSmall，只查比较 / 模式查不出这种写法。
    '\\b(?:\\w*(?:Exception|Error)|error|check|failure)\\s*\\(\\s*$_negativeLiteral\\s*[,)]',
  ].join('|'),
);
