import 'package:fushi_cli/src/ops/op_spec.dart';
import 'package:fushi_cli/src/ops/specs/audiobook_package_ops.dart';
import 'package:fushi_cli/src/ops/specs/dictionary_ops.dart';
import 'package:fushi_cli/src/ops/specs/download_job_ops.dart';
import 'package:fushi_cli/src/ops/specs/download_ops.dart';
import 'package:fushi_cli/src/ops/specs/game_ocr_ops.dart';
import 'package:fushi_cli/src/ops/specs/host_job_ops.dart';
import 'package:fushi_cli/src/ops/specs/leaderboard_ops.dart';
import 'package:fushi_cli/src/ops/specs/library_archive_ops.dart';
import 'package:fushi_cli/src/ops/specs/music_playlist_ops.dart';
import 'package:fushi_cli/src/ops/specs/profile_combo_ops.dart';
import 'package:fushi_cli/src/ops/specs/remote_debug_ops.dart';
import 'package:fushi_cli/src/ops/specs/restore_point_ops.dart';
import 'package:fushi_cli/src/ops/specs/server_storage_ops.dart';
import 'package:fushi_cli/src/ops/specs/server_task_ops.dart';
import 'package:fushi_cli/src/ops/specs/srs_deck_ops.dart';
import 'package:fushi_cli/src/ops/specs/srs_lookup_ops.dart';
import 'package:fushi_cli/src/ops/specs/srs_model_ops.dart';
import 'package:fushi_cli/src/ops/specs/srs_pending_ops.dart';
import 'package:fushi_cli/src/ops/specs/srs_rebuild_ops.dart';
import 'package:fushi_cli/src/ops/specs/subscription_ops.dart';
import 'package:fushi_cli/src/ops/specs/tts_studio_ops.dart';
import 'package:fushi_cli/src/ops/specs/url_import_ops.dart';
import 'package:fushi_cli/src/ops/specs/video_discovery_ops.dart';
import 'package:fushi_cli/src/ops/specs/voice_pack_ops.dart';
import 'package:fushi_cli/src/ops/specs/web_search_ops.dart';

/// `lib/src/ops/specs/` 里声明的**全部** [OpSpec]，按 `类名.成员名` 记。
///
/// 新增一条声明不进这张表，`test/ops/op_spec_declarations_guard_test.dart` 的「表与源码一致」就红
/// （这张表是运行时一侧，源码扫描是另一侧）。按它派生的检查：同一个守卫逐条过 [validateOpSpec]；
/// 无头服务端的 `server_op_parity_test.dart` 要求每条 app 面的声明在服务端都表过态（已接 / 不适用 /
/// 未接，`docs/agent/server-parity-gaps.md` 的操作表）。服务端 admin 自己声明的那批（`fushi_server` 的
/// `admin_endpoints.dart`）不在这里，由 `packages/fushi_server/test/admin_route_table_guard_test.dart`
/// 按登记后的路由表逐条过同一道 [validateOpSpec]。
const Map<String, OpSpec> kDeclaredOpSpecs = <String, OpSpec>{
  'AppDownloadOps.list': AppDownloadOps.list,
  'AppDownloadOps.targets': AppDownloadOps.targets,
  'AppDownloadOps.details': AppDownloadOps.details,
  'AppDownloadOps.subtitles': AppDownloadOps.subtitles,
  'AppDownloadOps.getOne': AppDownloadOps.getOne,
  'AppDownloadOps.add': AppDownloadOps.add,
  'AppDownloadOps.cancel': AppDownloadOps.cancel,
  'AppDownloadOps.retry': AppDownloadOps.retry,
  'AppDownloadOps.resume': AppDownloadOps.resume,
  'AppDownloadOps.priority': AppDownloadOps.priority,
  'AppDownloadOps.delete': AppDownloadOps.delete,
  'ServerDownloadOps.list': ServerDownloadOps.list,
  'ServerDownloadOps.details': ServerDownloadOps.details,
  'ServerDownloadOps.subtitles': ServerDownloadOps.subtitles,
  'ServerDownloadOps.getOne': ServerDownloadOps.getOne,
  'ServerDownloadOps.add': ServerDownloadOps.add,
  'ServerDownloadOps.addWithTrackers': ServerDownloadOps.addWithTrackers,
  'ServerDownloadOps.cancel': ServerDownloadOps.cancel,
  'ServerDownloadOps.retry': ServerDownloadOps.retry,
  'ServerDownloadOps.resume': ServerDownloadOps.resume,
  'ServerDownloadOps.priority': ServerDownloadOps.priority,
  'ServerDownloadOps.delete': ServerDownloadOps.delete,
  'InterconnectDownloadOps.list': InterconnectDownloadOps.list,
  'InterconnectDownloadOps.subtitles': InterconnectDownloadOps.subtitles,
  'InterconnectDownloadOps.add': InterconnectDownloadOps.add,
  'InterconnectDownloadOps.cancel': InterconnectDownloadOps.cancel,
  'InterconnectDownloadOps.retry': InterconnectDownloadOps.retry,
  'InterconnectDownloadOps.delete': InterconnectDownloadOps.delete,
  'DictionaryOps.headwordsSearch': DictionaryOps.headwordsSearch,
  'DictionaryOps.articleGet': DictionaryOps.articleGet,
  'ServerDictionaryOps.headwordsSearch': ServerDictionaryOps.headwordsSearch,
  'ServerDictionaryOps.articleGet': ServerDictionaryOps.articleGet,
  'DownloadJobOps.relocate': DownloadJobOps.relocate,
  'DownloadJobOps.importEarly': DownloadJobOps.importEarly,
  'GameOcrOps.pause': GameOcrOps.pause,
  'HostJobOps.input': HostJobOps.input,
  'HostJobOps.result': HostJobOps.result,
  'HostJobOps.resultNamed': HostJobOps.resultNamed,
  'ServerHostJobOps.list': ServerHostJobOps.list,
  'ServerHostJobOps.delete': ServerHostJobOps.delete,
  'InterconnectHostJobOps.list': InterconnectHostJobOps.list,
  'InterconnectHostJobOps.create': InterconnectHostJobOps.create,
  'InterconnectHostJobOps.getOne': InterconnectHostJobOps.getOne,
  'InterconnectHostJobOps.match': InterconnectHostJobOps.match,
  'InterconnectHostJobOps.start': InterconnectHostJobOps.start,
  'InterconnectHostJobOps.delete': InterconnectHostJobOps.delete,
  'LeaderboardOps.status': LeaderboardOps.status,
  'LeaderboardOps.recoveryImport': LeaderboardOps.recoveryImport,
  'LibraryArchiveOps.archive': LibraryArchiveOps.archive,
  'LibraryArchiveOps.unarchive': LibraryArchiveOps.unarchive,
  'MusicPlaylistOps.setOrder': MusicPlaylistOps.setOrder,
  'ProfileComboOps.show': ProfileComboOps.show,
  'ProfileComboOps.split': ProfileComboOps.split,
  'ProfileComboOps.restore': ProfileComboOps.restore,
  'ProfileComboOps.workShow': ProfileComboOps.workShow,
  'ProfileComboOps.workSplit': ProfileComboOps.workSplit,
  'ProfileComboOps.workRestore': ProfileComboOps.workRestore,
  'SrsPendingOps.resolve': SrsPendingOps.resolve,
  'SrsLookupOps.exposures': SrsLookupOps.exposures,
  'SrsRebuildOps.status': SrsRebuildOps.status,
  'SrsRebuildOps.start': SrsRebuildOps.start,
  'SrsRebuildOps.follow': SrsRebuildOps.follow,
  'SrsRebuildOps.cancel': SrsRebuildOps.cancel,
  'SrsRebuildOps.revert': SrsRebuildOps.revert,
  'SrsRebuildOps.clear': SrsRebuildOps.clear,
  'SrsRebuildOps.discard': SrsRebuildOps.discard,
  'SrsDeckOps.order': SrsDeckOps.order,
  'SrsDeckOps.updateOrder': SrsDeckOps.updateOrder,
  'SrsModelOps.templates': SrsModelOps.templates,
  'SrsModelOps.styling': SrsModelOps.styling,
  'SrsModelOps.updateTemplates': SrsModelOps.updateTemplates,
  'SrsModelOps.updateStyling': SrsModelOps.updateStyling,
  'InterconnectRemoteDebugOps.status': InterconnectRemoteDebugOps.status,
  'InterconnectRemoteDebugOps.logs': InterconnectRemoteDebugOps.logs,
  'InterconnectRemoteDebugOps.inbox': InterconnectRemoteDebugOps.inbox,
  'AppRemoteDebugOps.status': AppRemoteDebugOps.status,
  'AppRemoteDebugOps.open': AppRemoteDebugOps.open,
  'AppRemoteDebugOps.close': AppRemoteDebugOps.close,
  'AppRemoteDebugOps.hostStatus': AppRemoteDebugOps.hostStatus,
  'AppRemoteDebugOps.hostLogs': AppRemoteDebugOps.hostLogs,
  'AppRemoteDebugOps.peers': AppRemoteDebugOps.peers,
  'AppRemoteDebugOps.peerLogs': AppRemoteDebugOps.peerLogs,
  'ServerStorageOps.usage': ServerStorageOps.usage,
  'ServerTaskOps.get': ServerTaskOps.get,
  'AppSubscriptionOps.list': AppSubscriptionOps.list,
  'AppSubscriptionOps.getOne': AppSubscriptionOps.getOne,
  'AppSubscriptionOps.items': AppSubscriptionOps.items,
  'AppSubscriptionOps.create': AppSubscriptionOps.create,
  'AppSubscriptionOps.checkAll': AppSubscriptionOps.checkAll,
  'AppSubscriptionOps.check': AppSubscriptionOps.check,
  'AppSubscriptionOps.setEnabled': AppSubscriptionOps.setEnabled,
  'AppSubscriptionOps.edit': AppSubscriptionOps.edit,
  'AppSubscriptionOps.delete': AppSubscriptionOps.delete,
  'ServerSubscriptionOps.list': ServerSubscriptionOps.list,
  'ServerSubscriptionOps.getOne': ServerSubscriptionOps.getOne,
  'ServerSubscriptionOps.items': ServerSubscriptionOps.items,
  'ServerSubscriptionOps.create': ServerSubscriptionOps.create,
  'ServerSubscriptionOps.checkAll': ServerSubscriptionOps.checkAll,
  'ServerSubscriptionOps.check': ServerSubscriptionOps.check,
  'ServerSubscriptionOps.setEnabled': ServerSubscriptionOps.setEnabled,
  'ServerSubscriptionOps.edit': ServerSubscriptionOps.edit,
  'ServerSubscriptionOps.delete': ServerSubscriptionOps.delete,
  'InterconnectSubscriptionOps.list': InterconnectSubscriptionOps.list,
  'InterconnectSubscriptionOps.create': InterconnectSubscriptionOps.create,
  'InterconnectSubscriptionOps.checkAll': InterconnectSubscriptionOps.checkAll,
  'InterconnectSubscriptionOps.check': InterconnectSubscriptionOps.check,
  'InterconnectSubscriptionOps.setEnabled':
      InterconnectSubscriptionOps.setEnabled,
  'InterconnectSubscriptionOps.delete': InterconnectSubscriptionOps.delete,
  'TtsStudioOps.voices': TtsStudioOps.voices,
  'TtsStudioOps.overview': TtsStudioOps.overview,
  'TtsStudioOps.status': TtsStudioOps.status,
  'TtsStudioOps.unvoiced': TtsStudioOps.unvoiced,
  'TtsStudioOps.render': TtsStudioOps.render,
  'TtsStudioOps.cancel': TtsStudioOps.cancel,
  'TtsStudioOps.retry': TtsStudioOps.retry,
  TtsStudioOps.cast,
  TtsStudioOps.castLines,
  TtsStudioOps.annotate,
  TtsStudioOps.annotateCancel,
  TtsStudioOps.setVoice,
  TtsStudioOps.setLine,
  TtsStudioOps.setLines,
  'VoicePackOps.list': VoicePackOps.list,
  'VoicePackOps.add': VoicePackOps.add,
  'VoicePackOps.update': VoicePackOps.update,
  'VoicePackOps.delete': VoicePackOps.delete,
  'AudiobookPackageOps.export': AudiobookPackageOps.export,
  'AudiobookPackageOps.plan': AudiobookPackageOps.plan,
  'AudiobookPackageOps.importPackage': AudiobookPackageOps.importPackage,
  'AudiobookPackageOps.task': AudiobookPackageOps.task,
  'AudiobookPackageOps.cancel': AudiobookPackageOps.cancel,
  'UrlImportOps.probe': UrlImportOps.probe,
  'UrlImportOps.importVideo': UrlImportOps.importVideo,
  'VideoDiscoveryOps.search': VideoDiscoveryOps.search,
  'VideoDiscoveryOps.resources': VideoDiscoveryOps.resources,
  'VideoDiscoveryOps.acquire': VideoDiscoveryOps.acquire,
  'WebSearchOps.search': WebSearchOps.search,
  'WebSearchOps.read': WebSearchOps.read,
  'RestorePointOps.list': RestorePointOps.list,
  'RestorePointOps.receivedList': RestorePointOps.receivedList,
  'RestorePointOps.receivedDelete': RestorePointOps.receivedDelete,
  'RestorePointOps.receivedExport': RestorePointOps.receivedExport,
  'RestorePointOps.autoStatus': RestorePointOps.autoStatus,
  'RestorePointOps.autoRun': RestorePointOps.autoRun,
  'RestorePointOps.restore': RestorePointOps.restore,
};
