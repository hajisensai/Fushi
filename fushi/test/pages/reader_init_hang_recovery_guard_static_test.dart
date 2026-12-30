import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart' show CatchClause;
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-437 源码守卫：打开书籍偶发永久卡加载、不恢复（双实例更易触发）。
///
/// 根因 = `_initBook` 整函数无 top-level try/catch，其内多处 DB await
/// （_resolveProfileAndSettings / db.getEpubBook / _resolveAudioSlot /
/// repo.findByBookKey）任一抛异常即逃逸出 async 链 → _book / _audioSlotResolved
/// 永不置好 → 尾部 setState 永不执行 → _buildBody 永远返回 spinner → WebView
/// 从不构造 → 唯一兜底超时 _startContentReadyTimeout 从不启动 → 永久卡加载、无恢复。
///
/// 修复 = `_initBook` 体抽进 `_initBookInner`，外层 top-level try/catch 在任何异常时
/// 确定性归还加载态（记真实异常 + toast 提示打开失败 + Navigator.pop 退回书架）。
///
/// 守卫断言修复结构在位：①`_initBook` 含 try{ await _initBookInner ... } catch；
/// ②catch 分支调恢复路径（FushiToast.show + Navigator.of(context).pop()）；
/// ③真正的 init 逻辑（DB await 链入口 _resolveProfileAndSettings）搬进 `_initBookInner`。
/// 删掉 try/catch 或恢复路径即红。ReaderFushiPage 过重（WebView + 音频 + 全
/// ProviderContainer），无法在 widget test 可靠拉起跑 _initBook，故落在最强可靠可落地的
/// 源码语料层（与 reader_* 一系列 *_static_test 同纪律）。
void main() {
  String read(String rel) {
    final File f = File(rel);
    expect(f.existsSync(), isTrue, reason: '文件不存在：$rel');
    return f.readAsStringSync().replaceAll('\r\n', '\n');
  }

  test('_initBook 用 top-level try/catch 包裹 _initBookInner 并确定性恢复加载态', () {
    final String src = read(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    );

    // ① 真正的 init 链被抽进 _initBookInner（DB await 入口在其中）。
    expect(
      src.contains('Future<void> _initBookInner() async {'),
      isTrue,
      reason: 'init 逻辑应抽进 _initBookInner 由 try 包裹',
    );
    final DartSource reader = DartSource(src);
    expect(
      reader
          .bodyCode('_initBookInner')
          .indexOf('_resolveProfileAndSettings(db)'),
      greaterThan(-1),
      reason: 'DB await 链应位于 _initBookInner 体内',
    );

    // ② _initBook 体内：try → await _initBookInner → catch → 恢复路径。
    final String bookBody = reader.bodyCode('_initBook');
    expect(
      bookBody.contains('try {'),
      isTrue,
      reason: '_initBook 必须有 top-level try',
    );
    expect(
      bookBody.contains('await _initBookInner();'),
      isTrue,
      reason: 'try 内应 await _initBookInner',
    );
    expect(
      bookBody.contains('} on Exception catch ('),
      isTrue,
      reason:
          '_initBook 必须收住任何运行期失败（Exception，非仅 FormatException）；'
          '编程错误（Error）照常上抛',
    );

    // ③ catch 分支确定性归还加载态：记异常 + toast + pop 退回书架，且 mounted 守卫。
    final String catchBody = reader.code(
      nodesOf<CatchClause>(reader.body('_initBook'))
          .singleWhere(
            (CatchClause clause) =>
                clause.exceptionType?.toSource() == 'Exception',
          )
          .body,
    );
    expect(
      catchBody.contains('if (!mounted) return;'),
      isTrue,
      reason: 'catch 内 setState/Navigator 前必须 mounted 守卫',
    );
    expect(
      catchBody.contains('FushiToast.show('),
      isTrue,
      reason: 'catch 必须提示用户打开失败',
    );
    expect(
      catchBody.contains('Navigator.of(context).pop()'),
      isTrue,
      reason: 'catch 必须退回书架，不让 spinner 永挂',
    );
    // 渐进重建 phase2：init 失败自动退与用户手动退（PopScope onWillPop）同窗竞发
    // 时不得连退两级——失败路径的 pop 必须共用 _popInProgress 锁（BUG-782 同款）。
    expect(
      catchBody.contains('if (_popInProgress) return;'),
      isTrue,
      reason: 'init 失败 pop 必须与用户退出共用 _popInProgress 合流锁',
    );
    expect(
      catchBody.contains('debugPrint(') ||
          catchBody.contains('ErrorLogService.instance.log('),
      isTrue,
      reason: 'catch 不得吞异常不留痕',
    );
  });
}
