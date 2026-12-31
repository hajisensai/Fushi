import 'package:material_ui/material_ui.dart';
import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';

/// 保护整个路由内容，包含被新路由盖住的页面。上锁时卸载子树，释放搜索、
/// 轮询、网页和缓存状态；验证通过后，重新建页。两种设计系统共用同一权限检查。
class MusicPluginPageGuard extends StatelessWidget {
  const MusicPluginPageGuard({
    super.key,
    required this.manager,
    required this.pluginId,
    required this.child,
  });

  final MusicPluginManager manager;
  final String pluginId;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: MediaLockSession.instance.unlocked,
    builder: (BuildContext context, bool unlocked, _) => StreamBuilder<void>(
      stream: manager.changes,
      builder: (BuildContext context, AsyncSnapshot<void> _) {
        // 借用别的设备的上锁插件：到期 / 收回时同样撤下（[MusicPluginManager.isHidden]）。
        if (manager.isGuest(pluginId)
            ? manager.isHidden(pluginId)
            : !unlocked && manager.isLocked(pluginId)) {
          return FushiPageScaffold(
            title: t.media_lock_unlock_title,
            body: const SizedBox.shrink(),
          );
        }
        return KeyedSubtree(key: ValueKey<String>(pluginId), child: child);
      },
    ),
  );
}
