/// 导出包页面（有声漫画包、有声书包）共用的版面与小工具。只组合公共组件，外观由它们按设计
/// 系统分流。
library;

import 'dart:io';

import 'package:fushi_engine/foundation/engine_paths.dart'
    show appScratchDirectory;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/storage/app_storage_areas.dart' show AppStorageArea;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

/// 包里记的导出方。
String mediaPackageAppLabel(AppModel appModel) {
  try {
    return 'fushi ${appModel.packageInfo.version}';
  } on Object {
    return 'fushi';
  }
}

/// 移动端分享用的暂存目录（[area] 下每次导出一个新子目录）。导出任务离开页面照跑，同一根下
/// 别的导出可能还在写 `.part`，所以只清掉没有导出在写的旧子目录，不整根删。
Future<Directory> mediaPackageShareStagingDir(
  AppStorageArea area,
  MangaAudioPackageTasks tasks,
) async {
  final Directory root = appScratchDirectory(area);
  final List<String> writing = <String>[
    for (final MangaAudioPackageTask task in tasks.tasks)
      if (task.kind == MangaAudioPackageTaskKind.export && !task.isTerminal)
        task.path,
  ];
  if (await root.exists()) {
    await for (final FileSystemEntity e in root.list()) {
      if (writing.any(
        (String path) => p.equals(e.path, path) || p.isWithin(e.path, path),
      )) {
        continue;
      }
      await e.delete(recursive: true);
    }
  }
  return Directory(
    p.join(root.path, '${DateTime.now().microsecondsSinceEpoch}'),
  ).create(recursive: true);
}

/// 页面正文：各块错峰进场。
class MediaPackagePageBody extends StatelessWidget {
  const MediaPackagePageBody({required this.sections, super.key});

  final List<Widget> sections;

  @override
  Widget build(BuildContext context) => FushiEntranceScope(
    child: ListView.separated(
      padding: EdgeInsets.only(
        top: 8 + MediaQuery.paddingOf(context).top,
        bottom: 24 + bottomSafeInsetOf(context),
        left: 16,
        right: 16,
      ),
      itemCount: sections.length,
      separatorBuilder: (BuildContext context, int index) =>
          const SizedBox(height: 12),
      itemBuilder: fushiStaggeredItemBuilder(
        (BuildContext context, int index) => sections[index],
      ),
    ),
  );
}

/// 主按钮 + 任务进度 / 取消。
class MediaPackageTaskFooter extends StatelessWidget {
  const MediaPackageTaskFooter({
    required this.keyPrefix,
    required this.task,
    required this.tasks,
    required this.runningLabel,
    required this.actionLabel,
    required this.actionIcon,
    required this.onAction,
    super.key,
  });

  final String keyPrefix;
  final MangaAudioPackageTask? task;
  final MangaAudioPackageTasks tasks;
  final String runningLabel;
  final String actionLabel;
  final IconData actionIcon;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final MangaAudioPackageTask? task = this.task;
    final bool running = task != null && !task.isTerminal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (running) ...<Widget>[
          Text(runningLabel, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 8),
          FushiLinearProgressIndicator(
            key: ValueKey<String>('$keyPrefix-progress'),
            value: task.progress,
          ),
          const SizedBox(height: 12),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            if (running && task.cancelToken.isCancelled == false)
              FushiPressScale(
                enabled: !task.committing,
                child: FushiTextButton(
                  key: ValueKey<String>('$keyPrefix-cancel'),
                  onPressed: task.committing ? null : () => tasks.cancel(task),
                  child: Text(t.cancel),
                ),
              ),
            const SizedBox(width: 8),
            FushiPressScale(
              enabled: onAction != null,
              child: FushiFilledButton.icon(
                key: ValueKey<String>('$keyPrefix-action'),
                onPressed: onAction,
                icon: FushiIcon(actionIcon),
                label: Text(actionLabel),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 导出 / 导入界面里的一组行（包的内容、这次导入的选项、撤销），不是设置项。
class MediaPackageSection extends StatelessWidget {
  const MediaPackageSection({required this.children, this.title, super.key});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) =>
      AdaptiveSettingsSection(title: title, children: children);
}
