// tests-for-changes: fushi/lib/**

/// 守卫：文件/目录选择器的统一入口纪律。
///
/// ## 为什么要守
///
/// `lib/src/media/import/real_path_directory_picker.dart` 是「选文件/选目录」的
/// 统一入口，存在的全部理由是**安卓**：
///
/// - `FilePicker.getDirectoryPath()` 在安卓是把 tree URI **拼**成一个路径串返回
///   （volume 映射不出来时直接退化成 `/`），而 SAF 授的是 URI 权限、不是路径权限
///   ——targetSdk 35 下没拿到全文件访问，`dart:io` 读这个路径必失败。扫描根、下载
///   根、数据根、mpv 着色器目录全是「选完之后要用 `dart:io` 反复读」的语义，于是
///   功能直接坏掉（真实症状：安卓加了本地来源库，却永远扫不出书）。
/// - `FilePicker.pickFiles()` 在安卓会把选中文件**复制一份到 app cache** 再返回缓存
///   路径：白拷一份大文件，且清缓存后该路径失效、长期引用悬空。
///
/// 统一入口按平台分流（桌面/iOS 原样调 file_picker，安卓走 SAF 解析真实路径 + 权限
/// 降级逃生口）。散在各处裸调 `FilePicker.platform.*` 就是绕过这套分流。
///
/// ## 守什么
///
/// **目录选择器：零豁免（一个例外，见下）**。目录是「选完要遍历」的强语义，没有
/// 「当场消费完就扔」的用法，所以不留自由裁量空间——新增裸 `getDirectoryPath(` 一律红。
///
/// **文件选择器：登记制**。文件确实有两类合法用法：
/// (a) 长期引用绝对路径（必须真实路径，走统一入口）；
/// (b) 导入时当场读完就拷进 app 存储（缓存副本无所谓，系统选择器反而更好用——
///     用户熟悉，且能触达 Downloads / 云盘 / 最近文件，见 board 1360）。
/// 分不出 (a)/(b) 的自动判据，所以改为**把现存裸调点全部登记在案**：每条附理由，
/// 新增未登记的调用点即红。这不是放行，是让这笔债可见、可审、只减不增。
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/scan_scale.dart';
import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 统一入口自身——它就是那层分流实现，当然要调 file_picker。
const String kPickerImpl =
    'lib/src/media/import/real_path_directory_picker.dart';

/// file_picker **平台实现的装饰层**：包住注册的 `FilePicker.platform`，只改写一个参数，
/// 其余参数原样转给被包住的实现。值 = 它唯一许改写的参数 + 安装门（装不装的唯一判据，
/// 必须出现在文件里）。
/// - BUG-3286 `WindowsOwnedFilePicker`：只决定 `lockParentWindow`（让系统对话框以 Fushi
///   主窗为 owner，视频全屏时不被压住），只在 Windows 装。
/// - BUG-5967 `FilePickerCopyNotice`：只接管 `onFileLoading`（安卓 / iOS 把选中文件复制进
///   缓存期间弹「正在准备所选文件…」，调用方自己的回调照常收到），只在注册实现是会复制、
///   会报进度的 `FilePickerIO` 时装。
/// - BUG-6364 `FilePickerFailureNotice`：一个参数都不改（`rewrites` 为空），只在 `inner.*`
///   抛出时经唯一上报口记日志、提示用户，再按「没选到」返回 null；所有平台都装，唯一的门是
///   「已经装过就不再套一层」。
///
/// 它们与 [kPickerImpl] 同类——是「选择器实现」这一层，不是调用点：所有调用点（含统一
/// 入口）最终都经 `FilePicker.platform` 走到它们，它们自己不发起任何选择，也不碰安卓 /
/// iOS 的真实路径分流。所以既不进「只减不增」的 [kFilePickerAllowlist]，也不算目录选择器
/// 「零豁免」的破例：目录零豁免防的是**调用点**绕过统一入口，而它们里面的
/// `inner.getDirectoryPath(` 是把统一入口发出的调用转发给真正的平台实现。
///
/// 豁免可证伪：「装饰层只做透传」那条用例钉死它们里面的选择器调用全部是 `inner.*`
/// 的一对一转发、只改写登记的那个参数、按登记的门安装、不出现任何平台分流。哪天
/// 谁开始自己调选择器或改了分流，那条会红，而不是被这里的豁免静默放过。
const Map<String, ({String rewrites, String installGate})>
kPickerPlatformDecorators = <String, ({String rewrites, String installGate})>{
  'lib/src/platform/desktop/windows_owned_file_picker.dart': (
    rewrites: 'lockParentWindow',
    installGate: 'Platform.isWindows',
  ),
  'lib/src/platform/mobile/file_picker_copy_notice.dart': (
    rewrites: 'onFileLoading',
    installGate: 'is! FilePickerIO',
  ),
  'lib/src/platform/file_picker_failure_notice.dart': (
    rewrites: '',
    installGate: 'is FilePickerFailureNotice',
  ),
};

/// 不算调用点、从两条调用点判据里剔除的「选择器实现层」文件。
final Set<String> kPickerImplementationLayer = <String>{
  kPickerImpl,
  ...kPickerPlatformDecorators.keys,
};

/// 允许裸调 `getDirectoryPath(` 的文件 → 理由。
///
/// 只有一条，且是**刻意**不走统一入口的：词典目录导入在安卓与 iOS 都走原生
/// `pickAndCopyDirectory` 分支（整目录复制进临时目录后导入，导完即删），压根不需要
/// 真实路径（iOS 上 `getDirectoryPath()` 交回的沙盒外路径 `dart:io` 读不了，
/// BUG-2786）；裸 `getDirectoryPath()` 只在桌面这条腿上跑，语义与统一入口一致。
/// 若哪天那条原生分支被拿掉，这一条也要跟着收回。
const Map<String, String> kDirectoryPickerAllowlist = <String, String>{
  'lib/src/pages/implementations/dictionary_dialog_page.dart':
      '安卓 / iOS 走原生 pickAndCopyDirectory 复制分支，此处仅桌面生效',
};

/// 允许裸调 `pickFiles(` 的文件 → 理由。**只减不增**。
///
/// BUG-2099 之后这份清单大幅缩短：凡是**按扩展名**选文件的调用点全部收编到
/// [kPickerImpl] 的 `pickSystemFilePath(s)` / `pickFilesByExtensions`，因为把扩展名
/// 过滤交给平台在移动端会让文件**置灰点不动**（安卓 SAF 只认 MIME，file_picker 把
/// `MimeTypeMap` 查不到的扩展名静默丢掉；iOS 的 `dyn.*` UTI 同理）。
/// 剩下的都是**不按扩展名过滤**的调用（`FileType.image` / `FileType.any`），或
/// Windows 专属入口——它们不受那条 MIME 丢弃路径影响。
const Map<String, String> kFilePickerAllowlist = <String, String>{
  // 不按扩展名过滤（FileType.image / FileType.any）：没有可被丢弃的扩展名清单。
  'lib/src/media/audiobook/book_import_dialog.dart':
      '书籍封面：FileType.image，选中即拷进 app 存储与原路径脱钩'
      '（书文件本身已收编到 pickFilesByExtensions）',
  'lib/src/pages/implementations/miscellaneous_settings_page.dart':
      '应用图标：FileType.image，拷进 app 存储（image_picker 在 Windows 无实现，TODO-1239）',
  'lib/src/media/music/lyrics/visualizer/lyric_visualizer_assets.dart':
      '全屏歌词动画素材包：FileType.image，选中即拷进 app 的素材库目录（importFiles），'
      '不长期引用原路径',
  'lib/src/utils/misc/gallery_image_picker.dart':
      '制卡图片：FileType.image，选中即读字节写进卡片，不长期引用',
  'lib/src/feedback/feedback_video.dart':
      '反馈视频：FileType.video（不按扩展名过滤），选中当场转码 / 复制进 app 的待传区，'
      '原路径不长期引用',
  'lib/src/media/manga/manga_ocr_settings_section.dart':
      '手动导入的 OCR 模型文件：FileType.any（模型文件无统一扩展名），选中即按清单'
      '校验字节数并拷进 app 的模型目录（MangaOcrModelImporter，原子 rename），'
      '原路径不入库。同一入口的「选择文件夹」走 pickRealDirectoryPath。',
  // Windows 专属入口（见 galgame SOP）：桌面原生对话框直接吃扩展名字符串，过滤
  // 可靠，且安卓那条腿根本跑不到。
  'lib/src/mining/galgame_add_flow.dart':
      'galgame exe：Windows 专属（见 galgame SOP），安卓无此入口',
  'lib/src/pages/implementations/texthooker_page.dart':
      'galgame exe / LunaHook tsv：Windows 专属（见 galgame SOP）',
};

/// 允许出现 `FileType.custom` 的文件 → 理由。**只减不增**。
///
/// 为什么要单独守这个字面量（BUG-2099）：安卓 SAF 只按 MIME 过滤，file_picker 的
/// `FileUtils.getMimeTypes()` 逐个扩展名查 `MimeTypeMap.getMimeTypeFromExtension()`，
/// **查不到就静默跳过**。`.mdx` / `.dsl` / `.ifo` / `.ass` / `.ssa` / `.aix` /
/// `.lua` / `.glsl` 都不在系统词表里，于是这些文件在选择器里全部灰掉、点不动
/// ——用户两次报同一个根因（「文件选择器直接对 mdx 是灰的」「导入视频字幕只能选
/// srt 不能选 ass」）。上面的登记制只拦「裸调 pickFiles」，拦不住「走了统一入口
/// 但又把 custom 传进去」，所以这条判据直接钉住字面量本身。
const Map<String, String> kCustomFileTypeAllowlist = <String, String>{
  // saveFile（保存对话框）：type 只决定「保存成什么类型」，不会让已存在的文件在
  // 选择器里置灰，不受 MIME 丢弃影响。
  'lib/src/pages/implementations/media_sources_view.dart':
      'saveFile：导出刮削诊断包 zip',
  'lib/src/media/audiobook/audiobook_clip_delivery.dart':
      'saveFile：导出有声书片段（小说 / 漫画有声书共用的交付步）',
  'lib/src/pages/implementations/video_fushi/clip_export.part.dart':
      'saveFile：导出视频片段',
  'lib/src/sync/sync_settings_schema/backup.part.dart': 'saveFile：导出备份 zip',
  'lib/src/media/privacy/media_backup_dialog.dart':
      'saveFile：导出加密音乐备份 fmbak（恢复时选文件走 pickRealFilePath）',
  'lib/src/utils/misc/log_exporter.dart': 'saveFile：导出日志',
  'lib/src/media/audiobook/asr_transcribe_sheet.dart': 'saveFile：导出转录字幕 srt',
  'lib/src/utils/misc/image_file_saver.dart': 'saveFile：桌面另存图片',
  'lib/src/pages/implementations/srs/srs_gen4_report_actions.dart':
      'saveFile：桌面导出记忆数据升级报告 json',
  // Windows 专属入口：桌面原生对话框按扩展名过滤可靠。
  'lib/src/mining/galgame_add_flow.dart':
      'galgame exe：Windows 专属（见 galgame SOP），安卓无此入口',
  'lib/src/pages/implementations/texthooker_page.dart':
      'galgame exe / LunaHook tsv：Windows 专属（见 galgame SOP）',
};

/// 整个入口仅桌面可达、因此文件内无行内平台分流的不带 `bytes:` 的 `saveFile` 调用点。
/// **只减不增**（BUG-6324）：移动端（Android / iOS）调用不带 `bytes:` 的 `FilePicker.saveFile`
/// 会直接抛 `ArgumentError('Bytes are required on Android & iOS when saving a file.')`。
const Map<String, String> kDesktopOnlySaveFileAllowlist = <String, String>{
  'lib/src/pages/implementations/texthooker_page.dart':
      'galgame LunaHook 导出：Windows 专属入口（见 galgame SOP）',
  'lib/src/media/privacy/media_backup_dialog.dart':
      '加密音乐备份入口在 settings_schema_media_privacy.dart 以 visible: (_) => isDesktopPlatform 守门',
};

/// 判断包含 `.saveFile(...)` 的作用域内是否已有桌面平台守卫（`isDesktopPlatform` /
/// `isDesktop` / `_isDesktop` / `savesToFile` / `Platform.isWindows|isAndroid|isIOS` /
/// `ImageSaveDestination.file`）。
final RegExp _kSaveFileDesktopGuardPattern = RegExp(
  r'\b(?:'
  r'isDesktopPlatform|isDesktop|_isDesktop|savesToFile|'
  r'ImageSaveDestination\.file|'
  r'Platform\.(?:isAndroid|isIOS|isWindows|isMacOS|isLinux)'
  r')\b',
);

/// 收集 [source] 中所有不带 `bytes:` 命名参数的 `.saveFile(...)` 调用行号，返回缺少
/// 桌面平台守卫的调用列表。
({int totalWithoutBytes, List<int> unguardedLines})
_auditSaveFileCallsWithoutBytes(String source) {
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final _SaveFileVisitor visitor = _SaveFileVisitor(unit);
  unit.accept(visitor);
  return (
    totalWithoutBytes: visitor.totalWithoutBytes,
    unguardedLines: visitor.unguardedLines,
  );
}

class _SaveFileVisitor extends RecursiveAstVisitor<void> {
  _SaveFileVisitor(this.unit);

  final CompilationUnit unit;
  int totalWithoutBytes = 0;
  final List<int> unguardedLines = <int>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == 'saveFile') {
      final bool passesBytes = node.argumentList.arguments.any(
        (Argument arg) => arg is NamedArgument && arg.name.lexeme == 'bytes',
      );
      if (!passesBytes) {
        totalWithoutBytes++;
        if (!_hasDesktopGuardInScope(node)) {
          unguardedLines.add(unit.lineInfo.getLocation(node.offset).lineNumber);
        }
      }
    }
    super.visitMethodInvocation(node);
  }

  static bool _hasDesktopGuardInScope(AstNode node) {
    for (AstNode? p = node.parent; p != null; p = p.parent) {
      if (p is MethodDeclaration || p is FunctionDeclaration) {
        if (_kSaveFileDesktopGuardPattern.hasMatch(p.toSource())) return true;
        // 私有方法（例如 PlatformImageFileSaver._saveAs）可能由同类的公开分支调用，
        // 向上再看外层类声明。
        continue;
      }
      if (p is ClassDeclaration) {
        return _kSaveFileDesktopGuardPattern.hasMatch(p.toSource());
      }
    }
    return false;
  }
}

/// 扫 `lib/` 下所有 .dart，返回调用了 `.<member>(` 的文件相对路径集合。
///
/// **受体一律不看，且容忍换行**。只匹配 `FilePicker.platform.getDirectoryPath(`
/// 这一种字面写法的守卫是假绿——实测两种写法都能静默绕过它：
/// - `dart format` 把长表达式折成 `await FilePicker.platform\n    .getDirectoryPath(`；
/// - 先 `final FilePickerPlatform fp = FilePicker.platform;` 再 `fp.getDirectoryPath(`。
/// 所以这里改成正则 `\.\s*<member>\s*\(`（`\s` 跨行）。`getDirectoryPath` /
/// `pickFiles` 这两个成员名在本仓只属于 file_picker，受体无关匹配不会误伤。
///
/// 只算**真调用**：注释先换成等长空白（`page_focus_ownership.dart` 在文档注释里
/// 举例提到了 `FilePicker.platform.pickFiles()`，那不是调用点）。
///
/// 剥离用共享的 `maskCommentsAndScriptLines`，而不是旧的「丢掉整行 `//`」。旧写法
/// 放过块注释与行尾注释，两个方向都会错：
/// - 注释掉的示例 `/* FilePicker.platform.pickFiles() */` 被当成真调用点 ⇒ 禁止型
///   断言假红；
/// - 反过来，把一处真调用暂时注释成 `/* ... */` 后它从命中集合里消失 ⇒「豁免清单
///   不得虚挂」那两条**要求型**断言凭空变红。
/// 掩码取旧行式剥离与 Dart 词法掩码的并集：整行 `//`（含三引号 JS/CSS 语料里的）
/// 照旧掩掉，同时补上块注释与行尾注释。等长掩码保留换行，正则里的 `\s` 仍能跨行
/// 匹配 `dart format` 折出来的 `FilePicker.platform\n    .pickFiles(`。
/// [_filesCalling] 的枚举面，单独抽出来只为了让「扫描规模哨兵」能断言**同一条**
/// 扫描路径（哨兵另写一份枚举只能证明磁盘上有文件，证明不了守卫真的读到了它们）。
List<SourceFile> _scannedDartFiles() => dartSourcesUnder('lib');

/// 扫 `lib/` 下所有 .dart，返回**正文里**出现 [literal] 的文件相对路径集合。
/// 与 [_filesCalling] 共用同一条枚举 + 注释掩码路径（注释里的举例不算数）。
Set<String> _filesContaining(String literal) {
  final Set<String> hits = <String>{};
  for (final SourceFile e in _scannedDartFiles()) {
    final String code = e.maskedScriptLines;
    if (code.contains(literal)) hits.add(e.path);
  }
  return hits;
}

Set<String> _filesCalling(String member) {
  final RegExp call = RegExp(r'\.\s*' + member + r'\s*\(');
  final Set<String> hits = <String>{};
  for (final SourceFile e in _scannedDartFiles()) {
    final String code = e.maskedScriptLines;
    if (call.hasMatch(code)) hits.add(e.path);
  }
  return hits;
}

void main() {
  test('扫描规模哨兵：lib/ 确实被枚举到了', () {
    expectScanScale(
      _scannedDartFiles().length,
      what: 'lib/ 下的 .dart',
      atLeast: 750,
      measured: 939,
    );
  });

  test('目录选择器：除统一入口与登记豁免外，不得裸调 getDirectoryPath', () {
    final Set<String> callers = _filesCalling('getDirectoryPath')
      ..removeAll(kPickerImplementationLayer);
    final Set<String> unexpected = callers.difference(
      kDirectoryPickerAllowlist.keys.toSet(),
    );
    expect(
      unexpected,
      isEmpty,
      reason:
          '目录选完要用 dart:io 遍历，安卓裸 getDirectoryPath 拼出来的路径串没有'
          '全文件访问权限读不了（甚至退化成 /）。请改用 pickRealDirectoryPath（见 '
          '$kPickerImpl）。',
    );
  });

  test('目录豁免清单不得虚挂（清单里的文件必须真的还在裸调）', () {
    final Set<String> callers = _filesCalling('getDirectoryPath')
      ..removeAll(kPickerImplementationLayer);
    for (final String path in kDirectoryPickerAllowlist.keys) {
      expect(
        callers,
        contains(path),
        reason:
            '$path 已不再裸调 getDirectoryPath，请把它从豁免清单删掉——'
            '清单只减不增，虚挂条目会让下一个人以为这里还有债。',
      );
    }
  });

  test('文件选择器：裸调 pickFiles 的文件必须已登记在案', () {
    final Set<String> callers = _filesCalling('pickFiles')
      ..removeAll(kPickerImplementationLayer);
    final Set<String> unexpected = callers.difference(
      kFilePickerAllowlist.keys.toSet(),
    );
    expect(
      unexpected,
      isEmpty,
      reason:
          '新增裸调 FilePicker.pickFiles。若选中的路径会被**长期引用**（存库/复扫/'
          '启动），必须走 pickRealFilePath；若只是导入时当场读完就拷进 app 存储，'
          '请在 kFilePickerAllowlist 里登记并写明理由。',
    );
  });

  test('文件豁免清单不得虚挂', () {
    final Set<String> callers = _filesCalling('pickFiles')
      ..removeAll(kPickerImplementationLayer);
    for (final String path in kFilePickerAllowlist.keys) {
      expect(
        callers,
        contains(path),
        reason: '$path 已不再裸调 pickFiles，请把它从豁免清单删掉（清单只减不增）。',
      );
    }
  });

  for (final MapEntry<String, ({String rewrites, String installGate})> decorator
      in kPickerPlatformDecorators.entries) {
    final String path = decorator.key;
    final String rewrites = decorator.value.rewrites;
    test('装饰层只做透传：$path 的选择器调用全是 inner.* 一对一转发', () {
      final String code = maskCommentsAndScriptLines(
        File(path).readAsStringSync(),
      );
      final CompilationUnit unit = DartSource.file(path).unit;
      final List<MethodInvocation> allCalls = nodesOf<MethodInvocation>(unit);
      const List<String> members = <String>[
        'pickFiles',
        'getDirectoryPath',
        'saveFile',
        'clearTemporaryFiles',
      ];
      for (final String member in members) {
        final int anyCalls = allCalls
            .where(
              (MethodInvocation call) =>
                  call.methodName.name == member && !isBareCall(call),
            )
            .length;
        final int innerCalls = allCalls
            .where(
              (MethodInvocation call) =>
                  call.methodName.name == member &&
                  receiverOf(call) is SimpleIdentifier &&
                  (receiverOf(call)! as SimpleIdentifier).name == 'inner',
            )
            .length;
        expect(innerCalls, 1, reason: '$path 必须把 $member 原样转给 inner（恰一次）');
        expect(
          anyCalls,
          innerCalls,
          reason:
              '$path 出现了 inner 之外的 $member 调用——'
              '装饰层不得自己发起选择；要新增调用点请走 $kPickerImpl。',
        );
      }
      // 不碰平台分流：安卓 / iOS 的真实路径分流只属于统一入口。
      expect(
        RegExp(
          r'\bisAndroid\b|\bisIOS\b|\bisMacOS\b|\bisLinux\b',
        ).hasMatch(code),
        isFalse,
        reason: '装饰层不得做平台分流（分流归 $kPickerImpl）',
      );
      expect(
        code,
        contains(decorator.value.installGate),
        reason: '$path 的安装必须以 ${decorator.value.installGate} 为门',
      );
      // 唯一改写的参数是登记的那一个：其余参数名与被转发值同名（原样透传）。
      final List<NamedArgument> forwarded = <NamedArgument>[
        for (final MethodInvocation call in allCalls)
          if (receiverOf(call) case SimpleIdentifier(name: 'inner'))
            for (final Argument arg in call.argumentList.arguments)
              if (arg is NamedArgument) arg,
      ];
      expect(forwarded, isNotEmpty);
      for (final NamedArgument arg in forwarded) {
        final String name = arg.name.lexeme;
        if (name == rewrites) continue;
        expect(
          arg.argumentExpression.toSource(),
          name,
          reason:
              '$path 改写了参数 $name——装饰层只许决定 $rewrites，'
              '其余必须原样透传',
        );
      }
    });
  }

  test('按扩展名选文件：lib/ 下不得再裸用 FileType.custom（BUG-2099）', () {
    final Set<String> users = _filesContaining('FileType.custom')
      ..remove(kPickerImpl);
    final Set<String> unexpected = users.difference(
      kCustomFileTypeAllowlist.keys.toSet(),
    );
    expect(
      unexpected,
      isEmpty,
      reason:
          '安卓 SAF 只认 MIME：file_picker 会把 MimeTypeMap 查不到的扩展名'
          '（mdx / dsl / ifo / ass / ssa / aix / lua / glsl…）静默丢掉，这些文件'
          '在选择器里是灰的、点不动。按扩展名选文件请走 $kPickerImpl 的 '
          'pickSystemFilePath(s) / pickFilesByExtensions（移动端自动降级成 '
          'FileType.any + Dart 端校验，桌面维持原生过滤）。',
    );
  });

  test('FileType.custom 豁免清单不得虚挂', () {
    final Set<String> users = _filesContaining('FileType.custom')
      ..remove(kPickerImpl);
    for (final String path in kCustomFileTypeAllowlist.keys) {
      expect(
        users,
        contains(path),
        reason: '$path 已不再用 FileType.custom，请把它从豁免清单删掉（只减不增）。',
      );
    }
  });

  test('统一入口文件本身存在（清单里的路径不是拼错的）', () {
    expect(File(kPickerImpl).existsSync(), isTrue);
    for (final String decorator in kPickerPlatformDecorators.keys) {
      expect(File(decorator).existsSync(), isTrue, reason: '$decorator 不存在');
    }
    for (final String path in <String>[
      ...kDirectoryPickerAllowlist.keys,
      ...kFilePickerAllowlist.keys,
      ...kCustomFileTypeAllowlist.keys,
      ...kDesktopOnlySaveFileAllowlist.keys,
    ]) {
      expect(File(path).existsSync(), isTrue, reason: '$path 不存在');
    }
  });

  test('BUG-6324：lib/ 下所有不带 bytes: 的 saveFile 调用必须有桌面平台守卫或登记为仅桌面入口', () {
    final List<String> offenders = <String>[];
    final Set<String> allowlistStillCalling = <String>{};
    int checkedWithoutBytes = 0;

    for (final SourceFile file in _scannedDartFiles()) {
      if (kPickerImplementationLayer.contains(file.path)) continue;
      if (!file.maskedScriptLines.contains('saveFile')) continue;
      final (:int totalWithoutBytes, :List<int> unguardedLines) =
          _auditSaveFileCallsWithoutBytes(file.text);
      checkedWithoutBytes += totalWithoutBytes;
      if (totalWithoutBytes > 0 &&
          kDesktopOnlySaveFileAllowlist.containsKey(file.path)) {
        allowlistStillCalling.add(file.path);
        continue;
      }
      for (final int line in unguardedLines) {
        offenders.add('${file.path}:$line');
      }
    }

    expect(
      checkedWithoutBytes,
      greaterThan(15),
      reason: '扫描规模哨兵：不带 bytes: 的 saveFile 调用点应超过 15 处',
    );
    expect(
      offenders,
      isEmpty,
      reason:
          'Android / iOS 调用不带 bytes: 的 FilePicker.saveFile 会抛 ArgumentError。'
          '请用桌面平台分支（isDesktopPlatform）+ 移动端 FushiShare.shareFiles 交付，'
          '或显式传 bytes:（仅适合极小文件）。违规点：\n${offenders.join('\n')}',
    );
    for (final String path in kDesktopOnlySaveFileAllowlist.keys) {
      expect(
        allowlistStillCalling,
        contains(path),
        reason: '$path 已不再有不带 bytes: 的 saveFile 调用，请把它从白名单移除（只减不增）。',
      );
    }
  });
}
