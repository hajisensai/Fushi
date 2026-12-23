import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiAlertDialog;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/visual_search/visual_search_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// 打开结果页；打不开返回 false。
typedef VisualSearchLauncher = Future<bool> Function(Uri url);

Future<bool> _launchInBrowser(Uri url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

/// 图片搜索的发送确认框：画出将要上传的那张裁切图、写明服务名与域名，用户点「上传并
/// 搜索」才联网。每次都问，没有「不再提示」。
///
/// 上传失败 / 打不开浏览器时留在框里说明原因，可直接重试或换服务；结果页已经拿到、只是
/// 没打开浏览器时，重试只重开浏览器，不再上传。关框即中止在途上传。
class VisualSearchDialog extends StatefulWidget {
  const VisualSearchDialog({
    required this.jpeg,
    this.createClient = HttpVisualSearchClient.new,
    this.launch = _launchInBrowser,
    super.key,
  });

  /// 将要上传的字节，预览画的就是它。
  final Uint8List jpeg;

  /// 建上传客户端。只在用户确认之后调用。
  final VisualSearchClient Function() createClient;

  final VisualSearchLauncher launch;

  @override
  State<VisualSearchDialog> createState() => _VisualSearchDialogState();
}

class _VisualSearchDialogState extends State<VisualSearchDialog> {
  VisualSearchService _service = VisualSearchService.googleLens;
  VisualSearchClient? _client;
  ({VisualSearchService service, Uri url})? _result;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _client?.close();
    super.dispose();
  }

  Future<void> _confirm() async {
    final VisualSearchService service = _service;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? error;
    try {
      final ({VisualSearchService service, Uri url})? known = _result;
      final Uri url;
      if (known != null && known.service == service) {
        url = known.url;
      } else {
        url = await (_client ??= widget.createClient()).upload(
          service,
          widget.jpeg,
        );
        if (!mounted) return; // 上传途中关了框：不再替用户弹浏览器。
        _result = (service: service, url: url);
      }
      if (await _open(url)) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      error = t.visual_search_browser_failed;
    } on VisualSearchException catch (failure, stack) {
      if (!mounted) return;
      ErrorLogService.instance.log('VisualSearch.upload', failure, stack);
      error = switch (failure.failure) {
        VisualSearchFailure.unreachable => t.visual_search_upload_failed(
          service: service.label,
        ),
        VisualSearchFailure.noResults => t.visual_search_no_results(
          service: service.label,
        ),
      };
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = error;
    });
  }

  Future<bool> _open(Uri url) async {
    try {
      return await widget.launch(url);
    } on PlatformException catch (error, stack) {
      ErrorLogService.instance.log('VisualSearch.launch', error, stack);
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final FushiSpringSpec spring = context.fushiMotion.spatialDefault;
    final String? error = _error;
    final String? status = _busy
        ? t.visual_search_uploading(service: _service.label)
        : error;
    return FushiAlertDialog(
      scrollable: true,
      icon: const FushiDialogHeroIcon(
        icon: FushiIcons.imageSearch,
        tone: FushiHeroTone.neutral,
      ),
      title: Text(t.visual_search_confirm_title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ClipRRect(
            borderRadius: FushiM3eShape.cardRadius,
            child: ColoredBox(
              color: fushiNeutralBlockColor(context),
              child: Padding(
                padding: EdgeInsets.all(tokens.spacing.gap),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: Image.memory(
                    widget.jpeg,
                    key: const ValueKey<String>('visual_search_preview'),
                    fit: BoxFit.contain,
                    semanticLabel: t.visual_search_preview_label,
                  ),
                ),
              ),
            ),
          ),
          SizedBox(height: tokens.spacing.gap),
          IgnorePointer(
            ignoring: _busy,
            child: adaptiveSegmentedButton<VisualSearchService>(
              context: context,
              segments: <ButtonSegment<VisualSearchService>>[
                for (final VisualSearchService service
                    in VisualSearchService.values)
                  ButtonSegment<VisualSearchService>(
                    value: service,
                    label: Text(service.label),
                    enabled: !_busy,
                  ),
              ],
              selected: <VisualSearchService>{_service},
              onSelectionChanged: (Set<VisualSearchService> picked) =>
                  setState(() {
                    _service = picked.single;
                    _error = null;
                  }),
            ),
          ),
          SizedBox(height: tokens.spacing.gap),
          Text(
            t.visual_search_confirm_body(
              service: _service.label,
              host: _service.host,
            ),
          ),
          FushiAnimatedSize(
            duration: spring.duration,
            curve: spring.curve,
            alignment: Alignment.topCenter,
            child: status == null
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: EdgeInsets.only(top: tokens.spacing.gap),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        status,
                        key: const ValueKey<String>('visual_search_status'),
                        style: _busy ? null : TextStyle(color: colors.error),
                      ),
                    ),
                  ),
          ),
        ],
      ),
      actions: <Widget>[
        FushiDialogAction(
          key: const ValueKey<String>('visual_search_cancel'),
          label: t.dialog_cancel,
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
        FushiDialogAction(
          key: const ValueKey<String>('visual_search_upload'),
          label: t.visual_search_confirm_upload,
          kind: FushiDialogActionKind.primary,
          onPressed: _busy ? null : () => unawaited(_confirm()),
        ),
      ],
    );
  }
}
