import 'package:fushi/src/reader/font_catalog.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/sync/font_sync.dart';

/// 同步只依赖全局字体设置及其写回接口，应用在装配时提供目录、读写入口。
class AppFontSyncLocal implements FontSyncLocal {
  AppFontSyncLocal({
    required String Function() root,
    required Future<ReaderSettings> Function() settings,
    required Future<void> Function(
      ReaderSettings,
      FontCatalogState,
      Map<String, List<Map<String, dynamic>>>,
    )
    persist,
  }) : _root = root,
       _settings = settings,
       _persist = persist;
  final String Function() _root;
  final Future<ReaderSettings> Function() _settings;
  final Future<void> Function(
    ReaderSettings,
    FontCatalogState,
    Map<String, List<Map<String, dynamic>>>,
  )
  _persist;
  @override
  String get fontsRoot => _root();

  /// 跨设备同步的是全局（激活配置）那份字体目录，不叠本机此刻打开着的作品会话。
  @override
  Future<FontCatalogState> readState() async =>
      (await _settings()).fontLibraryState(scope: FontLibraryScope.global);

  @override
  Future<void> applyState(FontCatalogState state) async {
    await _persist(
      await _settings(),
      state,
      <String, List<Map<String, dynamic>>>{
        for (final FontTarget target in FontTarget.values)
          if (state.hasTarget(ReaderSettings.fontKeyForTarget(target)))
            ReaderSettings.fontKeyForTarget(target): state.fontListForTarget(
              ReaderSettings.fontKeyForTarget(target),
            ),
      },
    );
  }
}
