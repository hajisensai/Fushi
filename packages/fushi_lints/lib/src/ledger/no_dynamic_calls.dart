import 'ledger.dart';

/// `fushi_no_dynamic_calls` 的账。规则说明见 `lib/src/rules/no_dynamic_calls.dart`。
///
/// 豁免表是 2026-12-02 启用规则时盘点出的全部现存 dynamic 调用（BUG-5765），按「文件 × kind」
/// 计数：棘轮只减不增，改成带类型的读法一处就把数字调小，归零删行。启用时全仓 lib/ 共
/// 59 处、12 个文件：多数是视频播放器把 media_kit 的 NativePlayer 句柄按 dynamic 持有
/// 后调 mpv 命令 / 属性，其余是 JSON / JS 回调值上的下标。
abstract final class DynamicCalls {
  static const String ruleName = 'fushi_no_dynamic_calls';

  /// 在 dynamic（或裸 `Function`）上的一次成员访问 / 调用 / 下标 / 运算符。
  static const String callKind = 'dynamic call';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/media/video/video_disc_menu.dart',
      DynamicCalls.callKind,
      1,
      'media_kit 的 NativePlayer 句柄按 dynamic 持有，mpv 命令 / 属性读写走 dynamic 调用',
    ),
    Allowance(
      'fushi/lib/src/media/video/video_disc_menu.part.dart',
      DynamicCalls.callKind,
      13,
      'media_kit 的 NativePlayer 句柄按 dynamic 持有，mpv 命令 / 属性读写走 dynamic 调用',
    ),
    Allowance(
      'fushi/lib/src/media/video/video_graphic_subtitle_timing.part.dart',
      DynamicCalls.callKind,
      1,
      'media_kit 的 NativePlayer 句柄按 dynamic 持有，mpv 命令 / 属性读写走 dynamic 调用',
    ),
    Allowance(
      'fushi/lib/src/media/video/video_lua_script_manager.dart',
      DynamicCalls.callKind,
      1,
      'media_kit 的 NativePlayer 句柄按 dynamic 持有，mpv 命令 / 属性读写走 dynamic 调用',
    ),
    Allowance(
      'fushi/lib/src/media/video/video_mpv_config.dart',
      DynamicCalls.callKind,
      3,
      'media_kit 的 NativePlayer 句柄按 dynamic 持有，mpv 命令 / 属性读写走 dynamic 调用',
    ),
    Allowance(
      'fushi/lib/src/media/video/video_player_controller.dart',
      DynamicCalls.callKind,
      24,
      'media_kit 的 NativePlayer 句柄按 dynamic 持有，mpv 命令 / 属性读写走 dynamic 调用',
    ),
    Allowance(
      'fushi/lib/src/media/video/video_shader_manager.dart',
      DynamicCalls.callKind,
      1,
      'media_kit 的 NativePlayer 句柄按 dynamic 持有，mpv 命令 / 属性读写走 dynamic 调用',
    ),
    Allowance(
      'fushi/lib/src/models/theme_notifier.dart',
      DynamicCalls.callKind,
      1,
      '偏好读取 _get 返回 dynamic，直接取 .isEmpty',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/dictionary_popup_webview.dart',
      DynamicCalls.callKind,
      8,
      'JS 回调回来的 extraData（JSON）逐层下标',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/video_remote_page.dart',
      DynamicCalls.callKind,
      4,
      '互联回包 JSON 的事件列表逐项下标',
    ),
    Allowance(
      'fushi/lib/src/utils/components/glass/fushi_glass_overlays.dart',
      DynamicCalls.callKind,
      1,
      '(child as dynamic).onChanged：取 RadioMenuButton 泛型实例的回调',
    ),
    Allowance(
      'packages/fushi_dictionary/lib/src/formats/dictionary_update_service.dart',
      DynamicCalls.callKind,
      1,
      'jsonDecode 结果下标',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 挂了本插件的全部包的 lib/（产品代码；别的按元素判的规则也只管 lib/）。测试里的 dynamic
    // （断言 JSON 回包、mock）不经产品路径，不管。
    scope: <String>[
      'fushi/lib/',
      'packages/fushi_anki/lib/',
      'packages/fushi_audio/lib/',
      'packages/fushi_cli/lib/',
      'packages/fushi_compute/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_corpus/lib/',
      'packages/fushi_dictionary/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_ffi_view/lib/',
      'packages/fushi_music/lib/',
      'packages/fushi_p2p/lib/',
      'packages/fushi_rwkv/lib/',
      'packages/fushi_server/lib/',
      'packages/fushi_srs/lib/',
      'packages/fushi_torrent/lib/',
      'packages/fushi_web_core/lib/',
    ],
    kinds: <String>{callKind},
    allowances: exemptions,
  );
}
