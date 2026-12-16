import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi_engine/sync/game_stream/game_stream_protocol.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// Moonlight-style stream settings. Returns the edited settings, or null when
/// dismissed without saving. [volumeAvailable] shows the receiver-only
/// "Stream volume" slider while true (the app passes whether this device has a
/// usable second display); null or false hides it.
///
/// [lookupPanelVisible] adds the "Game text and dictionary" switch (null
/// hides it): a display choice of this device, not a stream parameter, so it
/// is reported through [onLookupPanelVisibleChanged] when the sheet is saved
/// with a different value instead of travelling in the returned settings.
Future<GameStreamVideoSettings?> showGameStreamSettingsSheet(
  BuildContext context, {
  required GameStreamVideoSettings initial,
  ValueListenable<bool>? volumeAvailable,
  bool? lookupPanelVisible,
  ValueChanged<bool>? onLookupPanelVisibleChanged,
}) {
  return adaptiveModalSheet<GameStreamVideoSettings>(
    context: context,
    showDragHandle: true,
    builder: (BuildContext context) => GameStreamSettingsSheet(
      initial: initial,
      volumeAvailable: volumeAvailable,
      lookupPanelVisible: lookupPanelVisible,
      onLookupPanelVisibleChanged: onLookupPanelVisibleChanged,
    ),
  );
}

class GameStreamSettingsSheet extends StatefulWidget {
  const GameStreamSettingsSheet({
    required this.initial,
    this.volumeAvailable,
    this.lookupPanelVisible,
    this.onLookupPanelVisibleChanged,
    super.key,
  });

  final GameStreamVideoSettings initial;

  /// Shows the "Stream volume" slider while its value is true; followed live,
  /// so a display that appears / goes away while the sheet is open adds /
  /// removes the row. A hidden slider keeps the stored value untouched.
  final ValueListenable<bool>? volumeAvailable;

  /// Whether this device shows the game's text (current line + dictionary)
  /// beside the stream; null hides the switch.
  final bool? lookupPanelVisible;

  /// Called on save when the switch was changed.
  final ValueChanged<bool>? onLookupPanelVisibleChanged;

  static const Key lookupPanelKey = ValueKey<String>(
    'game-stream-settings-lookup-panel',
  );
  static const Key saveKey = ValueKey<String>('game-stream-settings-save');
  static const Key volumeKey = ValueKey<String>('game-stream-settings-volume');
  static const Key muteHostKey = ValueKey<String>(
    'game-stream-settings-mute-host',
  );

  @override
  State<GameStreamSettingsSheet> createState() =>
      _GameStreamSettingsSheetState();
}

class _GameStreamSettingsSheetState extends State<GameStreamSettingsSheet>
    with StateResourceScope<GameStreamSettingsSheet> {
  late GameStreamVideoSettings _settings = widget.initial;
  late bool? _lookupPanelVisible = widget.lookupPanelVisible;

  @override
  void initState() {
    super.initState();
    _listenVolumeAvailable();
  }

  void _listenVolumeAvailable() {
    final ValueListenable<bool>? listenable = widget.volumeAvailable;
    if (listenable != null) {
      listenTo(listenable, _onVolumeAvailableChanged, slot: #volumeAvailable);
    } else {
      onTeardown(() {}, slot: #volumeAvailable);
    }
  }

  @override
  void didUpdateWidget(GameStreamSettingsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.volumeAvailable != widget.volumeAvailable) {
      _listenVolumeAvailable();
    }
  }

  void _onVolumeAvailableChanged() {
    if (mounted) setState(() {});
  }

  /// Bitrate follows the Moonlight table until the user moves the slider.
  late bool _bitrateTouched =
      widget.initial.bitrateKbps !=
      GameStreamVideoSettings.recommendedBitrateKbps(
        maxHeight: widget.initial.maxHeight,
        maxFps: widget.initial.maxFps,
      );

  void _update(GameStreamVideoSettings next) {
    setState(() {
      _settings = _bitrateTouched
          ? next
          : next.copyWith(
              bitrateKbps: GameStreamVideoSettings.recommendedBitrateKbps(
                maxHeight: next.maxHeight,
                maxFps: next.maxFps,
              ),
            );
    });
  }

  static String _heightLabel(int height) => switch (height) {
    2160 => '4K',
    1440 => '1440p',
    _ => '${height}p',
  };

  static String bitrateLabel(int kbps) =>
      '${(kbps / 1000).toStringAsFixed(kbps < 10000 ? 1 : 0)} Mbps';

  String _codecLabel(GameStreamCodec codec) => switch (codec) {
    GameStreamCodec.auto => t.game_stream_settings_codec_auto,
    GameStreamCodec.h264 => 'H.264',
    GameStreamCodec.vp8 => 'VP8',
    GameStreamCodec.vp9 => 'VP9',
    GameStreamCodec.av1 => 'AV1',
  };

  @override
  Widget build(BuildContext context) {
    // Log-scale slider: 0.5 → 150 Mbps spans three decades; a linear slider
    // would leave the common 5–30 Mbps range in the first tenth of the track.
    final double minLog = _log(GameStreamVideoSettings.minBitrateKbps);
    final double maxLog = _log(GameStreamVideoSettings.maxBitrateKbps);
    final bool? lookupPanelVisible = _lookupPanelVisible;
    final List<Widget> rows = <Widget>[
      if (lookupPanelVisible != null)
        AdaptiveSettingsSwitchRow(
          key: GameStreamSettingsSheet.lookupPanelKey,
          title: t.game_stream_settings_lookup_panel,
          subtitle: t.game_stream_settings_lookup_panel_hint,
          value: lookupPanelVisible,
          onChanged: (bool value) =>
              setState(() => _lookupPanelVisible = value),
        ),
      AdaptiveSettingsSegmentedRow<int>(
        title: t.game_stream_settings_resolution,
        subtitle: t.game_stream_settings_resolution_hint,
        segments: <ButtonSegment<int>>[
          for (final int height in GameStreamVideoSettings.heightChoices)
            ButtonSegment<int>(
              value: height,
              label: Text(_heightLabel(height)),
            ),
        ],
        selected: _settings.maxHeight,
        onChanged: (int value) => _update(_settings.copyWith(maxHeight: value)),
      ),
      AdaptiveSettingsSegmentedRow<int>(
        title: t.game_stream_settings_fps,
        segments: <ButtonSegment<int>>[
          for (final int fps in GameStreamVideoSettings.fpsChoices)
            ButtonSegment<int>(value: fps, label: Text('$fps')),
        ],
        selected: GameStreamVideoSettings.fpsChoices.contains(_settings.maxFps)
            ? _settings.maxFps
            : 60,
        onChanged: (int value) => _update(_settings.copyWith(maxFps: value)),
      ),
      AdaptiveSettingsSliderRow(
        title: t.game_stream_settings_bitrate,
        readout: bitrateLabel(_settings.bitrateKbps),
        min: minLog,
        max: maxLog,
        step: (maxLog - minLog) / 60,
        value: _log(_settings.bitrateKbps).clamp(minLog, maxLog),
        onChanged: (double value) => setState(() {
          _bitrateTouched = true;
          _settings = _settings.copyWith(
            bitrateKbps: _roundBitrate(_exp(value)),
          );
        }),
      ),
      AdaptiveSettingsSwitchRow(
        title: t.game_stream_settings_adaptive,
        subtitle: t.game_stream_settings_adaptive_hint,
        value: _settings.adaptiveBitrate,
        onChanged: (bool value) => setState(
          () => _settings = _settings.copyWith(adaptiveBitrate: value),
        ),
      ),
      AdaptiveSettingsSegmentedRow<GameStreamDegradation>(
        title: t.game_stream_settings_degradation,
        segments: <ButtonSegment<GameStreamDegradation>>[
          ButtonSegment<GameStreamDegradation>(
            value: GameStreamDegradation.balanced,
            label: Text(t.game_stream_settings_degradation_balanced),
          ),
          ButtonSegment<GameStreamDegradation>(
            value: GameStreamDegradation.maintainFramerate,
            label: Text(t.game_stream_settings_degradation_framerate),
          ),
          ButtonSegment<GameStreamDegradation>(
            value: GameStreamDegradation.maintainResolution,
            label: Text(t.game_stream_settings_degradation_resolution),
          ),
        ],
        selected: _settings.degradation,
        onChanged: (GameStreamDegradation value) =>
            setState(() => _settings = _settings.copyWith(degradation: value)),
      ),
      AdaptiveSettingsSegmentedRow<GameStreamCodec>(
        title: t.game_stream_settings_codec,
        subtitle: t.game_stream_settings_codec_hint,
        segments: <ButtonSegment<GameStreamCodec>>[
          for (final GameStreamCodec codec in GameStreamCodec.values)
            ButtonSegment<GameStreamCodec>(
              value: codec,
              label: Text(_codecLabel(codec)),
            ),
        ],
        selected: _settings.codec,
        onChanged: (GameStreamCodec value) =>
            setState(() => _settings = _settings.copyWith(codec: value)),
      ),
      AdaptiveSettingsSegmentedRow<GameStreamInputFocus>(
        title: t.game_stream_settings_input_focus,
        subtitle: t.game_stream_settings_input_focus_hint,
        segments: <ButtonSegment<GameStreamInputFocus>>[
          ButtonSegment<GameStreamInputFocus>(
            value: GameStreamInputFocus.background,
            label: Text(t.game_stream_settings_input_background),
          ),
          ButtonSegment<GameStreamInputFocus>(
            value: GameStreamInputFocus.foreground,
            label: Text(t.game_stream_settings_input_foreground),
          ),
        ],
        selected: _settings.inputFocus,
        onChanged: (GameStreamInputFocus value) =>
            setState(() => _settings = _settings.copyWith(inputFocus: value)),
      ),
      AdaptiveSettingsSwitchRow(
        title: t.game_stream_settings_audio,
        value: _settings.audio,
        onChanged: (bool value) =>
            setState(() => _settings = _settings.copyWith(audio: value)),
      ),
      AdaptiveSettingsSwitchRow(
        key: GameStreamSettingsSheet.muteHostKey,
        title: t.game_stream_settings_mute_host,
        subtitle: t.game_stream_settings_mute_host_hint,
        value: _settings.muteHost,
        onChanged: (bool value) =>
            setState(() => _settings = _settings.copyWith(muteHost: value)),
      ),
      if (widget.volumeAvailable?.value ?? false)
        AdaptiveSettingsSliderRow(
          key: GameStreamSettingsSheet.volumeKey,
          title: t.game_stream_settings_volume,
          subtitle: t.game_stream_settings_volume_hint,
          readout: '${_settings.volumePercent}%',
          min: GameStreamVideoSettings.minVolumePercent.toDouble(),
          max: GameStreamVideoSettings.maxVolumePercent.toDouble(),
          divisions:
              (GameStreamVideoSettings.maxVolumePercent -
                  GameStreamVideoSettings.minVolumePercent) ~/
              GameStreamVideoSettings.volumePercentStep,
          value: _settings.volumePercent.toDouble(),
          onChanged: (double value) => setState(
            () => _settings = _settings.copyWith(volumePercent: value.round()),
          ),
        ),
    ];
    // M3E 底部弹层：共享弹层框（标题 + 底部动作区靠右），设置行沿用设置
    // kit 的自适应行，逐行错峰进场。
    return FushiModalSheetFrame(
      title: t.game_stream_settings_title,
      leadingIcon: FushiIcons.settings,
      maxHeightFactor: 0.85,
      body: FushiEntranceScope(
        child: ListView.builder(
          itemCount: rows.length,
          itemBuilder: fushiStaggeredItemBuilder(
            (BuildContext context, int index) => rows[index],
          ),
        ),
      ),
      footer: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FushiTextButton(
            onPressed: () => setState(() {
              _bitrateTouched = false;
              if (_lookupPanelVisible != null) _lookupPanelVisible = true;
              _settings = const GameStreamVideoSettings().copyWith(
                bitrateKbps: GameStreamVideoSettings.recommendedBitrateKbps(
                  maxHeight: 1080,
                  maxFps: 60,
                ),
              );
            }),
            child: Text(t.game_stream_settings_reset),
          ),
          // 两枚按钮之间留出间距：Apple 下是两颗相邻胶囊，贴着会粘成一块。
          const SizedBox(width: 8),
          FushiFilledButton(
            key: GameStreamSettingsSheet.saveKey,
            onPressed: () {
              final bool? lookupPanelVisible = _lookupPanelVisible;
              if (lookupPanelVisible != null &&
                  lookupPanelVisible != widget.lookupPanelVisible) {
                widget.onLookupPanelVisibleChanged?.call(lookupPanelVisible);
              }
              Navigator.of(context).pop(_settings);
            },
            child: Text(t.game_stream_settings_save),
          ),
        ],
      ),
    );
  }
}

double _log(int kbps) => math.log(kbps.toDouble());

int _exp(double value) => math.exp(value).round();

/// 0.5–10 Mbps in 0.5 steps, above that whole Mbps: the readout never shows
/// meaningless precision like "23.7 Mbps".
int _roundBitrate(int kbps) {
  final int step = kbps < 10000 ? 500 : 1000;
  return ((kbps / step).round() * step).clamp(
    GameStreamVideoSettings.minBitrateKbps,
    GameStreamVideoSettings.maxBitrateKbps,
  );
}
