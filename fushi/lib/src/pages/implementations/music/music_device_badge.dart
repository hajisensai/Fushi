import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/server/interconnect_music_catalog.dart';
import 'package:fushi/src/media/music/server/music_device_library.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:material_ui/material_ui.dart' show Theme;

/// 曲库里「来自哪台已配对设备」的小图标：连得上是设备图标，离线换成断开图标。
IconData musicDeviceIcon({required bool online}) =>
    online ? FushiIcons.devices : FushiIcons.cloudOff;

/// 设备名；离线时写明离线（副标题、tooltip 与语义标签同一份）。
String musicDeviceLabel(MusicDeviceSource device) => device.online
    ? device.name
    : t.music_device_offline_label(name: device.name);

/// 点了离线设备上的条目：说明为什么放不了，并立刻重新探测（设备刚开机时不用等下一轮）。
void musicDeviceOfflineTapped(MusicDeviceSource device) {
  FushiToast.show(
    msg: t.music_device_offline_hint(name: device.name),
    severity: ToastSeverity.warning,
  );
  final InterconnectMusicCatalog? catalog = InterconnectMusicCatalog.instance;
  if (catalog != null) unawaited(catalog.refresh(force: true));
}

/// 标题旁的设备小图标；tooltip / 语义念出设备名（一位艺人可以在几台设备上）。上线 / 离线时
/// 图标淡入淡出切换。两套设计系统共用同一字形，颜色各取自己的次要色。
class MusicDeviceBadge extends StatelessWidget {
  const MusicDeviceBadge({required this.devices, this.size = 14, super.key});

  final List<MusicDeviceSource> devices;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bool online = devices.any((MusicDeviceSource d) => d.online);
    final String label = devices.map(musicDeviceLabel).join('\n');
    Widget icon(Color color) => FushiTooltip(
      message: label,
      child: Semantics(
        label: label,
        child: AnimatedSwitcher(
          duration: fushiMotionDuration(context, FushiMotion.short),
          child: FushiIcon(
            musicDeviceIcon(online: online),
            key: ValueKey<bool>(online),
            size: size,
            color: color,
          ),
        ),
      ),
    );
    return FushiSkinSwitch(
      apple: (BuildContext context) =>
          icon(appleColorsOf(context).secondaryLabel),
      material: (BuildContext context) =>
          icon(Theme.of(context).colorScheme.onSurfaceVariant),
    );
  }
}

/// 离线设备的条目减淡（与「服务器没配」的行同一档）；上线时淡回来。[device] 为 null 原样返回。
class MusicDeviceDim extends StatelessWidget {
  const MusicDeviceDim({required this.online, required this.child, super.key});

  final bool online;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedOpacity(
    opacity: online ? 1 : 0.5,
    duration: fushiMotionDuration(context, FushiMotion.short),
    child: child,
  );
}
