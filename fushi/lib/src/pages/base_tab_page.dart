import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/media_type.dart';
import 'package:fushi/src/pages/base_module_tab_page.dart';
import 'package:fushi/src/pages/implementations/media_source_picker_dialog_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

export 'package:fushi/src/pages/base_page.dart' show AppModelScope;

/// A template for a single media type's tab body content in the main menu.
///
/// [BaseModuleTabPage] 的 MediaSource 特化子类：在共通 tab 生命周期之上
/// 绑定 [MediaType]（tabRefreshNotifier 刷新信号 + [MediaSource] 代理渲染）。
abstract class BaseTabPage extends BaseModuleTabPage {
  const BaseTabPage({super.key});

  @override
  BaseTabPageState<BaseTabPage> createState();
}

abstract class BaseTabPageState<T extends BaseTabPage>
    extends BaseModuleTabPageState<T> {
  @override
  void initState() {
    super.initState();
    listenTo(mediaType.tabRefreshNotifier, refresh);
  }

  // refresh() 已上提到 BaseModuleTabPageState（守卫式 setState），此处继承。

  @override
  Widget build(BuildContext context) {
    return mediaSource.buildHistoryPage();
  }

  MediaType get mediaType;

  MediaSource get mediaSource =>
      appModel.getCurrentSourceForMediaType(mediaType: mediaType);

  bool _isSearchBarFocused = false;

  void onFocusChanged({required bool focused}) async {
    _isSearchBarFocused = focused;

    if (!_isSearchBarFocused) {
      setState(() {});
    } else {
      if (!mediaSource.implementsSearch) {
        final focusScope = FocusScope.of(context);
        await mediaSource.onSearchBarTap(
          context: context,
          ref: ref,
          appModel: appModel,
        );
        setState(() {});
        focusScope.unfocus();
      }
    }
  }

  Widget buildChangeSourceButton() {
    return FushiIconButton(
      size: textTheme.titleLarge?.fontSize,
      tooltip: t.change_source,
      icon: mediaSource.icon,
      onTap: () async {
        await showAppDialog(
          context: context,
          builder: (context) =>
              MediaSourcePickerDialogPage(mediaType: mediaType),
        );
        mediaType.refreshTab();
      },
    );
  }

  Widget buildBackButton({required VoidCallback onTap}) {
    return FushiIconButton(
      size: textTheme.titleLarge?.fontSize,
      tooltip: t.back,
      icon: FushiIcons.back,
      onTap: onTap,
    );
  }
}
