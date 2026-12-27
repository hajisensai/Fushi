import 'package:fushi/src/media/acquisition/media_acquisition_backends.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';

/// 「AI 下载」小说域的在线源后端（已启用的插件逐个搜）。
///
/// 只在小说在线源可用（页面 / 控制通道的 `includeOnlineSources`）时取。
final RestrictedSlot<MediaAcquisitionBackend Function(AppModel appModel)>
onlineNovelAcquisitionBackend =
    RestrictedSlot<MediaAcquisitionBackend Function(AppModel appModel)>(
      'online novel acquisition backend',
    );
