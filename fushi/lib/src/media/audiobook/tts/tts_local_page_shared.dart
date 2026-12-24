/// 本机 TTS 引擎管理页（GPT-SoVITS / Irodori-TTS / VOICEVOX / AivisSpeech）的公共片段。
///
/// 只收纳三处完全相同的状态文案、控件行、进度条、声音预设创建与页面骨架；各引擎专属的
/// 参数、下载源、安装步骤与条款提示仍留在各自页面里，Apple / Material 两套外观均经由
/// 现有 `SettingsKitScaffold` / `AdaptiveSettingsRow` / `Fushi*` 组件保持不变。
///
/// 这里刻意不调用 `AdaptiveSettingsSection`，避免绕开
/// `settings_single_declaration_ratchet_test.dart` 的手搭分组清单。
library;

import 'dart:math';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/tts/local/local_service_process.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:material_ui/material_ui.dart';

/// 字节数的人类可读形式（GB 保留一位，其余按 MB 取整）。
String formatTtsLocalBytes(int bytes) {
  const int mb = 1024 * 1024;
  const int gb = 1024 * mb;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(1)} GB';
  return '${(bytes / mb).toStringAsFixed(0)} MB';
}

/// 本机推理服务阶段 / 失败原因的状态文案。
String ttsLocalServerStatusText({
  required LocalServicePhase phase,
  required LocalServiceFailure? failure,
  required bool isExternal,
  required String endpoint,
}) => switch (phase) {
  LocalServicePhase.stopped => t.audiobook_tts_local_server_stopped,
  LocalServicePhase.starting => t.audiobook_tts_local_server_starting,
  LocalServicePhase.running when isExternal =>
    t.audiobook_tts_local_server_external(endpoint: endpoint),
  LocalServicePhase.running => t.audiobook_tts_local_server_running(
    endpoint: endpoint,
  ),
  LocalServicePhase.failed => switch (failure) {
    LocalServiceFailure.notInstalled =>
      t.audiobook_tts_local_server_failed_missing,
    LocalServiceFailure.spawnFailed =>
      t.audiobook_tts_local_server_failed_spawn,
    LocalServiceFailure.timeout => t.audiobook_tts_local_server_failed_timeout,
    LocalServiceFailure.exited ||
    null => t.audiobook_tts_local_server_failed_exited,
  },
};

/// 设置行右侧的次要说明文字。
Widget buildTtsLocalSecondaryText(BuildContext context, String text) => Text(
  text,
  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
    color: fushiNeutralSecondaryForeground(context),
  ),
);

/// 本机服务状态与启动 / 停止按钮行（外部拉起的服务禁用停止按钮）。
Widget buildTtsLocalServerRow({
  required Key rowKey,
  required Key actionKey,
  required LocalServiceProcess server,
  required String endpoint,
  required VoidCallback onStart,
  required VoidCallback onStop,
}) {
  final bool running = server.isRunning;
  final bool starting = server.phase == LocalServicePhase.starting;
  return AdaptiveSettingsRow(
    key: rowKey,
    icon: FushiIcons.server,
    showIcon: true,
    title: t.audiobook_tts_local_server,
    subtitle: ttsLocalServerStatusText(
      phase: server.phase,
      failure: server.failure,
      isExternal: server.isExternal,
      endpoint: endpoint,
    ),
    subtitleMaxLines: 3,
    trailing: starting
        ? const SizedBox.square(
            dimension: 18,
            child: FushiCircularProgressIndicator(strokeWidth: 2),
          )
        : FushiTextButton.icon(
            key: actionKey,
            onPressed: running ? (server.isExternal ? null : onStop) : onStart,
            icon: FushiIcon(running ? FushiIcons.stop : FushiIcons.play),
            label: Text(
              running
                  ? t.audiobook_tts_local_stop
                  : t.audiobook_tts_local_start,
            ),
          ),
  );
}

/// 下载 / 解压 / 安装进度块。
Widget buildTtsLocalProgressBlock({
  required BuildContext context,
  required Key key,
  required String label,
  required double? value,
  int? maxLines = 4,
}) => Padding(
  key: key,
  padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      Text(
        label,
        maxLines: maxLines,
        overflow: maxLines == null ? null : TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodyMedium,
      ),
      const SizedBox(height: 10),
      FushiLinearProgressIndicator(value: value),
    ],
  ),
);

/// 页面底部居中的删除 / 移除按钮。
Widget buildTtsLocalRemoveButton({
  required Key key,
  required String label,
  required VoidCallback onPressed,
  bool destructive = true,
}) => Center(
  child: FushiTextButton.icon(
    key: key,
    destructive: destructive,
    onPressed: onPressed,
    icon: const FushiIcon(FushiIcons.delete),
    label: Text(label),
  ),
);

/// 新建 / 换引擎时的初始参数：引擎声明的非凭据默认值。
Map<String, String> ttsDefaultParams(TtsProviderDescriptor descriptor) =>
    <String, String>{
      for (final TtsParamSpec spec in descriptor.params)
        if (spec.kind != TtsParamKind.secret && spec.defaultValue != null)
          spec.key: spec.defaultValue!,
    };

/// 新声音预设的 id（随机、不可猜，跨设备不撞）。
String newTtsPresetId() {
  final Random random = Random.secure();
  return 'tts_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${random.nextInt(1 << 32).toRadixString(36)}';
}

/// 新建并保存一条指向本机 TTS 服务的声音预设，若当前无默认预设则同时设为回退预设。
Future<String> createAndSaveTtsLocalVoicePreset({
  required TtsServices services,
  required String providerId,
  required String name,
  required Map<String, String> extraParams,
}) async {
  final TtsPresetStore store = services.store;
  final TtsProviderDescriptor descriptor = services.registry[providerId]!;
  final TtsVoicePreset preset = TtsVoicePreset(
    id: newTtsPresetId(),
    providerId: descriptor.id,
    name: name,
    params: <String, String>{...ttsDefaultParams(descriptor), ...extraParams},
  );
  await store.savePresets(<TtsVoicePreset>[...store.loadPresets(), preset]);
  if (store.activePresetId == null) {
    await store.setFallbackPresetId(preset.id);
  }
  return preset.id;
}

/// 三个本机 TTS 管理页共用的滚动列表与交错进场骨架。
class TtsLocalPageScaffold extends StatelessWidget {
  const TtsLocalPageScaffold({
    required this.title,
    required this.listKey,
    required this.entranceKeyPrefix,
    required this.installedView,
    required this.sections,
    super.key,
  });

  final String title;
  final Key listKey;
  final String entranceKeyPrefix;
  final bool installedView;
  final List<Widget> sections;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double inset = settingsDetailHorizontalInset(context);
    return SettingsKitScaffold(
      title: title,
      leadingIcon: FushiIcons.voice,
      leadingTone: SettingsIconTone.purple,
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) => FushiEntranceScope(
            // 装好 ↔ 安装中两套分组互换时重开进场窗口。
            replayKey: installedView,
            child: ListView(
              controller: controller,
              key: listKey,
              padding: EdgeInsets.fromLTRB(
                inset,
                tokens.spacing.gap + MediaQuery.paddingOf(context).top,
                inset,
                tokens.spacing.page + bottomSafeInsetOf(context),
              ),
              children: <Widget>[
                for (int i = 0; i < sections.length; i++)
                  FushiStaggeredEntrance(
                    key: ValueKey<String>(
                      '$entranceKeyPrefix-${installedView ? 'installed' : 'install'}-$i',
                    ),
                    index: i,
                    child: sections[i],
                  ),
              ],
            ),
          ),
    );
  }
}
