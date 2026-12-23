import 'package:fushi/src/models/discovery_host.dart' show DiscoveryHost;
import 'package:fushi/src/models/preferences_repository.dart'
    show PreferencesRepository;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/media/discovery/discovery_labels.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/source_toggle_section.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';

/// 「发现来源」开关区：统一发现页的内置源逐个可停用。
///
/// 停用清单（`discovery_disabled_sources`）从发现页上线起就存在，这里是它唯一的
/// UI，不新造第二套状态：读写的就是那一个偏好。
///
/// BT 站不在这一区：Fushi 不内置任何 BT 站，用户添加的 BT 站在发现页展开成
/// `isUserConfigured` 源（启停在「BT 站」设置区那条记录上），按下面的过滤自然
/// 不进这里。旧版本停用清单里残留的 `nyaa` / `sukebei` id 不再对应任何源，无害。
///
/// 源列表直接遍历运行期注册表 [MediaDiscoveryService.sources]，而不是在设置层
/// 抄一份 id 清单：抄一份就要靠守卫测试盯着两边别漂，而遍历真身根本不会漂。
class DiscoverySourceSettingsSection extends ConsumerStatefulWidget {
  const DiscoverySourceSettingsSection({super.key});

  @override
  ConsumerState<DiscoverySourceSettingsSection> createState() =>
      _DiscoverySourceSettingsSectionState();
}

class _DiscoverySourceSettingsSectionState
    extends ConsumerState<DiscoverySourceSettingsSection> {
  @override
  Widget build(BuildContext context) {
    final DiscoveryHost discovery = ref.watch(discoveryHostProvider);
    // 停用清单是偏好：切配置 / 同步设置只换偏好表，发现域不通知。
    ref.watch(
      preferencesRepositoryProvider.select(
        (PreferencesRepository p) => p.discoveryDisabledSources,
      ),
    );
    // 只列**内置**源：自配源（OPDS / AList / BT 站）的开关是它自己那条记录上的
    // `enabled`，
    // 由各自的配置区管。两套开关同时作用在一个源上会两头对不上，见
    // [MediaDiscoverySource.isUserConfigured]。
    final List<MediaDiscoverySource> sources = discovery
        .mediaDiscoveryService
        .sources
        .where((MediaDiscoverySource s) => !s.isUserConfigured)
        .toList(growable: false);
    final Set<String> disabled = discovery.discoveryDisabledSourceIds;
    // 与 TorrentSettingsSection 同一条 16px 左右基线：
    // 设置详情 pane 里本区与它上下相邻，不对齐会一眼看出是两块拼上去的。
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: FushiDesignTokens.of(context).spacing.rowHorizontal,
      ),
      child: Column(
        key: const ValueKey<String>('discovery-source-settings'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SourceSectionHeading(
            title: t.discovery_sources_settings_title,
            hint: t.discovery_sources_settings_hint,
            icon: Icons.travel_explore_outlined,
          ),
          SourceToggleList(
            keyPrefix: 'discovery-source',
            rows: <SourceToggleRow>[
              for (final MediaDiscoverySource source in sources)
                SourceToggleRow(
                  id: source.id,
                  title: source.displayName,
                  subtitle: t.discovery_source_kinds_label(
                    kinds: _kindsLabel(source),
                  ),
                  enabled: !disabled.contains(source.id),
                ),
            ],
            onChanged: (String sourceId, bool enabled) async {
              await discovery.setDiscoverySourceEnabled(sourceId, enabled);
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
    );
  }

  /// 源覆盖的域，按枚举声明序拼成一行——不按 Set 的迭代序，那个序不稳定，
  /// 会让同一台设备上两次打开设置看到不同顺序。
  String _kindsLabel(MediaDiscoverySource source) {
    final Set<DiscoveryMediaKind> kinds = source.capabilities.kinds;
    return DiscoveryMediaKind.values
        .where(kinds.contains)
        .map(discoveryMediaKindLabel)
        .join(' · ');
  }
}
