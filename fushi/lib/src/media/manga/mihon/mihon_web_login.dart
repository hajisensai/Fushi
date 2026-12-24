import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/manga/cookie/manga_cookie_jar.dart';
import 'package:fushi/src/media/manga/cookie/source_web_login_page.dart';
import 'package:fushi/src/media/manga/mihon/mihon_cookie_jar.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi/src/utils/app_ui_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 该源能不能在 app 里登录，以及登录页要打开哪个地址；不能则返回 null。
///
/// 两个条件缺一不可：
/// 1. [runtime] 能消费浏览器里的登录态：要么宿主持有 cookie、登录完导出给它
///    （桌面 sidecar，[HostCookieMihonRuntime]），要么扩展直接读平台浏览器那份
///    （Android，[BrowserCookieMihonRuntime]，BUG-2479）。判据是**能力**，不是
///    `Platform.isXxx`。
/// 2. 该源报得出能解析出 host 的 [baseUrl]。有些源的 baseUrl 是空串或相对地址，
///    那样既开不了登录页，也无从决定 cookie 的域。
///
/// 抽成纯函数是为了能被直接断言：这种「决定入口显不显示」的判据一旦悄悄恒假，
/// 表现就是按钮从此不出现，而任何页面测试都不会因此变红。
Uri? mihonLoginTarget({required Object? runtime, required String baseUrl}) {
  if (runtime is! HostCookieMihonRuntime &&
      runtime is! BrowserCookieMihonRuntime) {
    return null;
  }
  final Uri? parsed = Uri.tryParse(baseUrl.trim());
  if (parsed == null || parsed.host.isEmpty) return null;
  return parsed;
}

/// 推一页 [MihonWebLoginPage] 并等用户登录完；返回 true = 登录态已交给运行时。
///
/// 作品页（锁定章节的引导）与源管理页共用这一个入口，两处对「哪种运行时怎么收尾」
/// 的答案必须一致。[runtime] 不满足 [mihonLoginTarget] 时直接返回 false。
Future<bool> openMihonWebLogin(
  BuildContext context, {
  required Object? runtime,
  required String sourceName,
  required String baseUrl,
  @visibleForTesting
  Widget Function(Uri target, MihonCookieJar? jar)? pageBuilder,
}) async {
  final Uri? target = mihonLoginTarget(runtime: runtime, baseUrl: baseUrl);
  if (target == null) return false;
  MihonCookieJar? jar;
  if (runtime is HostCookieMihonRuntime) {
    final MangaCookieJar hostJar = runtime.cookieJar;
    if (hostJar is! MihonCookieJar) return false;
    jar = hostJar;
  }
  final bool? saved = await Navigator.of(context).push<bool>(
    MaterialPageRoute<bool>(
      fullscreenDialog: true,
      // 路由层中和界面整体缩放（BUG-2522）：不包的话 WebView 纹理按 view/s 的画布
      // 栅格化、再被 FittedBox 拉伸 s 倍，登录页整个发糊。与阅读器 / 漫画页同一范式。
      builder: (BuildContext _) => FushiAppUiScaleNeutralizer(
        child:
            pageBuilder?.call(target, jar) ??
            MihonWebLoginPage(
              sourceName: sourceName,
              baseUrl: target,
              jar: jar,
            ),
      ),
    ),
  );
  return saved ?? false;
}

/// 加载失败时给的「登录」按钮（视频 / 漫画源的作品页、浏览页错误区）。
///
/// 源站要登录才给内容时，扩展报的错五花八门（401、空列表、站点自己的提示页），
/// 判不出「是不是因为没登录」，所以不猜：只要该源能在 app 里登录（[mihonLoginTarget]）
/// 就在错误旁边给入口，不能则不占位。登录成功后提示并调 [onLoggedIn]（页面重新加载）。
class MihonLoginAction extends StatelessWidget {
  const MihonLoginAction({
    required this.runtime,
    required this.sourceName,
    required this.baseUrl,
    required this.onLoggedIn,
    super.key,
  });

  final Object? runtime;
  final String sourceName;
  final String baseUrl;
  final Future<void> Function() onLoggedIn;

  Future<void> _login(BuildContext context) async {
    final bool saved = await openMihonWebLogin(
      context,
      runtime: runtime,
      sourceName: sourceName,
      baseUrl: baseUrl,
    );
    if (!saved) return;
    FushiToast.show(msg: t.mihon_source_login_saved);
    await onLoggedIn();
  }

  @override
  Widget build(BuildContext context) {
    if (mihonLoginTarget(runtime: runtime, baseUrl: baseUrl) == null) {
      return const SizedBox.shrink();
    }
    return FushiFilledButton.tonalIcon(
      key: const ValueKey<String>('mihon_source_login_action'),
      onPressed: () => unawaited(_login(context)),
      icon: const FushiIcon(FushiIcons.login),
      label: Text(t.mihon_source_login),
    );
  }
}
