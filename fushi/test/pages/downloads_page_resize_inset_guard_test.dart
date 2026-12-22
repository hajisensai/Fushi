import 'dart:io';

import 'package:fushi/src/pages/implementations/browse_navigation.dart';
import 'package:test/test.dart';

/// 源码守卫（BUG-1003）：「浏览」页（[BrowsePage]，原「下载」页 → 内联
/// [AnimeDownloadDialog]）的 [Scaffold] 必须显式 `resizeToAvoidBottomInset: false`。
///
/// 根因：内联下载流程把 apikey / 搜番 / Nyaa 查询 / 通用磁力等**输入框全放在页面
/// 上半部**，中段结果列表是唯一的 `Expanded`、「下载任务」折叠区贴底。默认
/// `resizeToAvoidBottomInset:true` 时，手机点顶部 apikey 输入框弹出软键盘会压掉
/// `Scaffold` body 高度 → 唯一弹性的中段被压扁 → 贴底任务区被顶到键盘上方、爬到
/// 顶部输入框边上（用户报「下载任务被输入框挤上去」）。关掉 inset 让键盘只覆盖下半部
/// 结果 / 任务区（打字时本就不看），顶部输入框保持可见、布局不反流。
///
/// 键盘弹出后的几何依赖真实 `MediaQuery.viewInsets` + 平台软键盘，widget 测试难稳定
/// 复现，故用源码扫描守卫钉住这行接线不被回退。
void main() {
  test(
    'browse_page 的 Scaffold 设 resizeToAvoidBottomInset:false（软键盘不顶掉贴底任务区）',
    () {
      final File f = File('lib/src/pages/implementations/browse_page.dart');
      expect(
        f.existsSync(),
        isTrue,
        reason: '找不到 browse_page.dart（路径变了要同步本守卫）',
      );
      final String src = f.readAsStringSync();

      // 必须出现在文件里且落在 Scaffold(...) 内（第一个 Scaffold 是浏览页本体）。
      final int scaffold = src.indexOf('Scaffold(');
      expect(scaffold, greaterThanOrEqualTo(0), reason: '下载页应是一个 Scaffold');
      // 2026-10 体验优化：inset 关闭收窄到「下载」页签（其它页签的搜索框需要
      // 键盘顶起 body），守卫改钉「下载页签 → false」这条条件接线。
      expect(
        src.contains('resizeToAvoidBottomInset: !onDownloads'),
        isTrue,
        reason:
            '下载页签的 Scaffold 必须 resizeToAvoidBottomInset:false，'
            '否则软键盘弹出会把贴底「下载任务」区顶到顶部输入框边上（BUG-1003）',
      );
      expect(
        RegExp(
          r'onDownloads\s*=\s*tabs\[controller\.index[^;]*'
          r'BrowseTab\.downloads;',
        ).hasMatch(src),
        isTrue,
        reason: 'onDownloads 必须按当前页签是否为「下载」求值（BUG-1003）',
      );
    },
  );

  test(
    'downloads task, subscription, and settings surfaces are full width',
    () {
      final String downloads = File(
        'lib/src/pages/implementations/browse_page.dart',
      ).readAsStringSync();
      final String jobs = File(
        'lib/src/pages/implementations/video_download_jobs_panel.dart',
      ).readAsStringSync();
      final String subscriptions = File(
        'lib/src/pages/implementations/video_download_subscriptions_panel.dart',
      ).readAsStringSync();

      // BUG-1858：`constrainWidth` 参数已删——全宽不再是调用点的一个选项，而是
      // 组件唯一的形态。锚点随之从「调用点传了 false」搬到「组件里没有限宽」。
      expect(downloads, contains('TorrentSettingsSection()'));
      final String torrentSettings = File(
        'lib/src/pages/implementations/torrent_settings_section.dart',
      ).readAsStringSync();
      expect(
        torrentSettings,
        isNot(contains('BoxConstraints(maxWidth:')),
        reason: 'BUG-1858: 下载设置表单与输入框都不再自设右边界',
      );
      expect(jobs, isNot(contains('BoxConstraints(maxWidth: 840)')));
      expect(subscriptions, isNot(contains('BoxConstraints(maxWidth: 840)')));
    },
  );
}
