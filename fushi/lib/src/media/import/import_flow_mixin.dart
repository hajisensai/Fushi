import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/startup/uninterruptible_tasks.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_sheet_header.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_preview.dart'
    show TextChapterPatternTooSlowException;
import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 导入失败 toast 的文案。已知的「用户能自己处理」的失败给可操作的本地化提示
/// （电子书容器损坏 / 下载不完整 → 请重新下载；Kindle 书有加密 / 是别种格式 → 说明原因），其余保持
/// `t.srt_import_error: $e` 原样带出唯一的可诊断原因。原始异常始终照常落
/// [ErrorLogService]，这里只决定给用户看什么。
String importFailureMessage(Object error) {
  if (error is EpubArchiveCorruptException) {
    return t.book_import_epub_corrupt;
  }
  if (error is KindleBookRejectedException) {
    return switch (error.rejection) {
      KindleBookRejection.encrypted => t.book_import_kindle_encrypted,
      KindleBookRejection.unsupported => t.book_import_kindle_unsupported,
    };
  }
  if (error is TextChapterPatternTooSlowException) {
    return t.book_import_chapters_pattern_slow;
  }
  return '${t.srt_import_error}: $error';
}

/// 导入对话框共享的「导入流程」mixin：逐步进度基础设施 + [runImport] 执行模板。
///
/// 书/有声书/视频三个导入对话框各自重复同一套流程外壳：`importing` 布尔 +
/// 进度比例/文案两个 [ValueNotifier] + `reportProgress` 写入器 + dispose 释放 +
/// build 里的进度块，以及「try/catch/finally + [ErrorLogService] 落日志 + 失败
/// toast + busy 复位」的导入执行骨架（审计 §1-K）。把它收敛到一处，消除手抄。
/// **零行为变化**：字段语义、`reportProgress` 签名、进度块像素结构与抽取前逐字等价。
///
/// 进度展示两种形态并存：book/audiobook 用 [buildProgressSection]（LinearProgress
/// + 逐步文案）+ [buildImportAction]；video 无逐步进度，仅用 `importing` 驱动自己
/// 的 `CircularProgressIndicator`——mixin 的进度 notifier 对它只是未使用字段，
/// 不给它凭空造出不存在的行为。
mixin ImportFlowMixin<T extends StatefulWidget> on State<T> {
  /// 是否正在导入。[runImport] 起止处自动 `setState(() => importing = …)`，
  /// 用于禁用确认按钮 / 切换 spinner / 显隐进度块。
  bool importing = false;

  /// 进度比例（0..1）。`null` 值喂给 [LinearProgressIndicator] 时显示不确定动画。
  final ValueNotifier<double> progress = ValueNotifier<double>(0);

  /// 进度文案（当前步骤名 / 正在复制的文件名等）。
  final ValueNotifier<String> progressMsg = ValueNotifier<String>('');

  /// 一次写入进度比例与文案（导入各阶段调用）。
  void reportProgress(double value, String msg) {
    progress.value = value;
    progressMsg.value = msg;
  }

  @override
  void dispose() {
    progress.dispose();
    progressMsg.dispose();
    super.dispose();
  }

  /// 导入执行模板（BUG-1117 的「导入异常静默逃逸 async zone」模式结构化）：
  ///
  /// 1. 起始 `setState(() => importing = true)`（禁用按钮 / 亮 spinner）；
  /// 2. `await action()`——**成功路径的 toast 与 `Navigator.pop(结果)` 由
  ///    [action] 自己做**（各对话框 pop 语义不同：book 回 bool、video 回 bookUid）；
  /// 3. 失败被捕获（绝不逃逸 zone）：[ErrorLogService] 以 [logTag] 为源落日志 +
  ///    `debugPrint`（[debugMessage] 可定制，默认 `'$logTag failed: $e'`）+ toast
  ///    [importFailureMessage]（LENGTH_LONG——错误文案带着唯一的可诊断原因，
  ///    SHORT 的 2s 读不完）——**不 pop**，对话框留在原地供用户改参重试；
  /// 4. finally `setState(() => importing = false)` 复位（mounted 门控）。
  ///
  /// [isCancelled] / [onCancelled]：用户主动取消类异常（如同名书弹窗选「否」）
  /// 不算错误——命中时不落日志、不 toast，交给 [onCancelled] 做取消提示与 pop。
  Future<void> runImport({
    required String logTag,
    required Future<void> Function() action,
    String Function(Object error)? debugMessage,
    bool Function(Object error)? isCancelled,
    VoidCallback? onCancelled,
  }) async {
    setState(() => importing = true);
    try {
      await UninterruptibleTaskRegistry.instance.run(
        UninterruptibleTaskKind.libraryImport,
        action,
      );
    } catch (e, stack) {
      if (isCancelled != null && isCancelled(e)) {
        onCancelled?.call();
      } else {
        ErrorLogService.instance.log(logTag, e, stack);
        debugPrint(
          debugMessage != null ? debugMessage(e) : '$logTag failed: $e',
        );
        if (mounted) {
          FushiToast.show(
            msg: importFailureMessage(e),
            severity: ToastSeverity.error,
            // 失败 toast 必须走 LONG：这条文案带着**唯一**的可诊断原因（哪一页缺、
            // 搜过哪些目录）。默认 SHORT 在桌面只有 2000ms（含两端 200ms 淡入淡出，
            // 实际可读约 1.6s），一条带路径的长错误根本读不完就没了，用户只能靠
            // 逐帧截图去抓——那不是提示，是障碍。
            toastLength: Toast.LENGTH_LONG,
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => importing = false);
      }
    }
  }

  /// 2026-10 体验优化：导入进行中禁止关闭对话框（返回键 / 点遮罩 / Esc）。
  ///
  /// 导入是不可中断的多步落库（复制文件 → 解析 → 匹配 → 写库），此前取消键与
  /// 返回键在导入中照样能 pop，对话框没了而导入仍在后台跑完，用户以为已取消，
  /// 回头书架里却多出一本（或半截失败没有任何提示）。没有真正的取消通道前，
  /// 唯一诚实的做法是导入期间不让关。
  Widget buildImportPopGuard({required Widget child}) {
    return PopScope<Object?>(canPop: !importing, child: child);
  }

  /// 「取消」按钮：导入进行中禁用（理由同 [buildImportPopGuard]）。
  Widget buildCancelAction(BuildContext context) {
    return FushiSheetAction.cancel(
      child: adaptiveDialogAction(
        context: context,
        onPressed: importing ? null : () => Navigator.pop(context),
        child: Text(t.dialog_cancel),
      ),
    );
  }

  /// 「导入」确认按钮：导入中禁用并渲 spinner + 文案，否则渲 [t.dialog_import]。
  /// 两个导入对话框逐字相同的 action 收敛到此；Enter/默认键语义由
  /// `adaptiveDialogAction(isDefaultAction: true)` 原样保留，焦点行为不变。
  ///
  /// [enabled] 为 false 时按钮同样禁用（对话框还有别的异步步骤在跑，如正在取文件，
  /// 这时开始导入会读到半途被改写的输入）。
  ///
  /// [label] 覆盖空闲态文案（默认 [t.dialog_import]）：导入后立即打开的流程
  /// （如粘贴文本阅读）用「阅读」更贴切；进行中文案不变。
  Widget buildImportAction(
    BuildContext context, {
    required VoidCallback onImport,
    bool enabled = true,
    String? label,
  }) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget button = adaptiveDialogAction(
      context: context,
      isDefaultAction: true,
      onPressed: importing || !enabled ? null : onImport,
      child: importing
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: tokens.spacing.gap * 2,
                  height: tokens.spacing.gap * 2,
                  child: adaptiveIndicator(
                    context: context,
                    strokeWidth: 2,
                    color: tokens.surfaces.primary,
                  ),
                ),
                SizedBox(width: tokens.spacing.gap),
                Text(t.dialog_importing),
              ],
            )
          : Text(label ?? t.dialog_import),
    );
    return FushiSheetAction.confirm(child: button);
  }

  /// 导入进行中时渲染的进度块组件序列：间距 + 进度条 + 间距 + 文案。
  ///
  /// 返回的是 **待 spread 进父级 `Column.children` 的 widget 列表**（不是包一层
  /// `Column`），所以宿主用 `if (importing) ...buildProgressSection(context, tokens)`
  /// 替换原内联块时，渲染树与抽取前逐字等价——不引入任何额外的布局层。
  List<Widget> buildProgressSection(
    BuildContext context,
    FushiDesignTokens tokens,
  ) {
    return <Widget>[
      SizedBox(height: tokens.spacing.card),
      ValueListenableBuilder<double>(
        valueListenable: progress,
        builder: (_, value, __) => FushiLinearProgressIndicator(value: value),
      ),
      SizedBox(height: tokens.spacing.gap / 2),
      ValueListenableBuilder<String>(
        valueListenable: progressMsg,
        builder: (_, msg, __) => Text(msg, style: tokens.type.metadata),
      ),
    ];
  }
}
