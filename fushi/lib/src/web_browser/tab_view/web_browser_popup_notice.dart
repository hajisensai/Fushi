import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/web_browser/data/web_browser_site_settings.dart';
import 'package:fushi_engine/foundation/pref_store.dart';

/// 「已拦截弹出式窗口」提示（BUG-5637）：默认档下被弹窗拦截拦下的新窗口提示一次，并给
/// 「允许并打开」——把该站弹窗设为允许，再用这次点按（真实的用户操作）打开被拦的地址。
///
/// app 内浏览器标签页与网页视频播放页共用。提示条是 [FushiSnackBar]（MD3 / 玻璃两套都由它
/// 分派）；拿不到 [ScaffoldMessenger] 或没有来源站点时退成只读的 [FushiToast]。
void showWebBrowserPopupBlockedNotice({
  required BuildContext context,
  required PrefStore prefs,
  required String? origin,
  required Uri? target,
  required void Function(Uri target) open,
}) {
  final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null || origin == null) {
    FushiToast.show(msg: t.web_browser_popup_blocked);
    return;
  }
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    FushiSnackBar(
      content: Text(t.web_browser_popup_blocked),
      action: SnackBarAction(
        label: t.web_browser_popup_allow_and_open,
        onPressed: () => unawaited(
          _allowPopupsAndOpen(
            prefs: prefs,
            origin: origin,
            target: target,
            open: open,
          ),
        ),
      ),
    ),
  );
}

Future<void> _allowPopupsAndOpen({
  required PrefStore prefs,
  required String origin,
  required Uri? target,
  required void Function(Uri target) open,
}) async {
  await WebBrowserSiteSettings(prefs).setDecision(
    origin,
    WebBrowserSitePermission.popups,
    WebBrowserPermissionDecision.allow,
  );
  if (target != null) open(target);
}
