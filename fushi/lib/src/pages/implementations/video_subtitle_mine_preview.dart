import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart'
    show DictionaryPopupShortcutRouting;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';

/// 全屏字幕浏览器制卡卡片里的词条预览。它同时是卡片字段的来源：与查词弹窗点「+」走同一份
/// `buildMinePayload`，所以释义、音高、词频等字段与平时制的卡逐项相同。只展示、不交互
/// （点到里面的「+」会绕过卡片上改好的范围）。外观由词典弹窗自己决定，与设计系统无关。
class VideoSubtitleMinePreview extends StatefulWidget {
  const VideoSubtitleMinePreview({
    required this.result,
    required this.onReady,
    super.key,
  });

  final DictionarySearchResult result;

  /// 这份结果画完了，[VideoSubtitleMinePreviewState.payloadFor] 可以取字段。
  final VoidCallback onReady;

  @override
  State<VideoSubtitleMinePreview> createState() =>
      VideoSubtitleMinePreviewState();
}

class VideoSubtitleMinePreviewState extends State<VideoSubtitleMinePreview> {
  final GlobalKey<DictionaryPopupWebViewState> _popup =
      GlobalKey<DictionaryPopupWebViewState>();

  /// 取这个词的卡片字段；词条还没画好 / 取不到返回 null。
  Future<Map<String, String>?> payloadFor({
    required String expression,
    required String reading,
  }) async {
    final DictionaryPopupWebViewState? popup = _popup.currentState;
    if (popup == null || !popup.hasRenderedResult(widget.result)) return null;
    return popup.buildMinePayloadFor(expression: expression, reading: reading);
  }

  void _onRendered() {
    // 换词后旧结果的迟到回执也会走到这里：只认当前这份。
    if (_popup.currentState?.hasRenderedResult(widget.result) ?? false) {
      widget.onReady();
    }
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: FushiAppUiScaleNeutralizer(
      child: DictionaryPopupWebView(
        key: _popup,
        result: widget.result,
        host: AppPopupBridgeHost(
          shortcutRouting: DictionaryPopupShortcutRouting.none,
          mining: null,
          favorites: null,
          selection: null,
          sentences: null,
          input: null,
          reading: null,
          browse: null,
          crossAppAudio: null,
          layout: PopupLayoutBridge(
            onRendered: _onRendered,
            onRenderError: null,
            onTapOutside: null,
            onScrolledToBottom: null,
            onScrolledUnderChanged: null,
            forwardScrollToHost: false,
            onTopPullReleased: null,
            onContentMetrics: null,
          ),
        ),
      ),
    ),
  );
}
