/// 有声书 / 字幕书登记的**用户本机原始音频文件**：判据、解析与删除。
/// 只服务删除确认框的「同时删除本地文件」，与播放装载是两条独立解析。
///
/// ## 可删清单的三条判据（必须同时成立）
///
/// 1. **路径来自显式登记的 `audioPaths`**。它是「这本书用了哪几个文件」的唯一
///    真相源——`AudioCue.audioFileIndex` 就是这张表的下标。没有这张表的行返回
///    空表，界面上因此**不摆**删除勾选框。
/// 2. **行上没有 `audioRoot`**（调用方传 `fromFolderScan: 库里的 audio_root 非空`，看库
///    里的原值，不看本机解析结果——解析不了的目录同样是标记）。旧版按目录导入的行只记了一个文件夹；启动修复
///    （[materializeLegacyAudioRoots]）把当时目录里的音频清单落进了 `audioPaths`，
///    但 `audioRoot` 留着当标记：这张表来自**目录扫描**，不是用户为这本书挑的文件。
///    那个年代一个文件夹放多本书是常规用法，按扫描结果删就是删 A 连 B 的音频一起
///    没，B 还留在架上变成打不开的壳。所以带 `audioRoot` 的行一个文件都不给删——
///    「这条记录没有可安全删除的文件清单」是要如实承认的状态。（同步下载的有声书
///    也带 `audioRoot`，指向 app 自己解包的目录，那些文件本来就由第 3 条排除。）
/// 3. **路径落在 app 有声书持久根之外**（[AudiobookStorage.isReferencedPath]）。
///    落在里面的是导入时 app 自己复制的副本，删书后由受管文件回收器随持久目录回收，
///    不是用户的原件。桌面端不勾「引用原文件」导入的书，`audioPaths` 存的全是
///    副本路径——这类书没有任何用户原件可删，同样不该摆勾选框。
///
/// 相对路径一律拒绝：`File(path).delete()` 会按进程 cwd 解析，删掉哪个文件取决于
/// app 当时的工作目录，那不是一个可以对用户负责的判据。
library;

import 'package:fushi_core/fushi_core.dart'
    show LocalFileDeleteReport, deleteLocalFiles;
import 'package:path/path.dart' as p;

import 'audiobook_storage.dart';
import 'legacy_audio_root_repair.dart' show materializeLegacyAudioRoots;

/// 纯函数：这条记录里**可安全删除的用户原件**路径（保持登记顺序、去重）。
/// 判据见库文档；不满足任一条的路径直接不出现在结果里。
///
/// [fromFolderScan] = 行上带 `audio_root`（库里的原值非空）：清单来自目录扫描，一个
/// 都不给删（判据 2）。
///
/// [persistRoot] 是 `<documents>/audiobooks` 绝对路径（[AudiobookStorage
/// .audiobooksRootDir]）；解析不出来时传空串，本函数返回空表——判不出「是不是
/// app 副本」时一个文件都不删，是这里唯一可接受的失败方向。
List<String> audiobookLocalFilePaths({
  required List<String>? audioPaths,
  required bool fromFolderScan,
  required String persistRoot,
}) {
  if (audioPaths == null || audioPaths.isEmpty) return const <String>[];
  if (fromFolderScan) return const <String>[];
  if (persistRoot.trim().isEmpty) return const <String>[];
  final List<String> out = <String>[];
  final Set<String> seen = <String>{};
  for (final String raw in audioPaths) {
    final String path = raw.trim();
    if (path.isEmpty || !p.isAbsolute(path)) continue;
    if (!AudiobookStorage.isReferencedPath(
      filePath: path,
      persistRoot: persistRoot,
    )) {
      continue;
    }
    if (seen.add(p.canonicalize(path))) out.add(path);
  }
  return out;
}

/// 纯函数：这条记录有没有可删的用户原件——删除确认框据此决定摆不摆
/// 「同时删除本地文件」勾选框。
bool audiobookHasLocalFiles({
  required List<String>? audioPaths,
  required bool fromFolderScan,
  required String persistRoot,
}) => audiobookLocalFilePaths(
  audioPaths: audioPaths,
  fromFolderScan: fromFolderScan,
  persistRoot: persistRoot,
).isNotEmpty;

/// [audiobookLocalFilePaths] 的取根版本（持久根从 [AudiobookStorage] 现取）。
Future<List<String>> resolveAudiobookLocalFiles(
  List<String>? audioPaths, {
  required bool fromFolderScan,
}) async => audiobookLocalFilePaths(
  audioPaths: audioPaths,
  fromFolderScan: fromFolderScan,
  persistRoot: await AudiobookStorage.audiobooksRootDir(),
);

/// [audiobookHasLocalFiles] 的取根版本。
Future<bool> resolveAudiobookHasLocalFiles(
  List<String>? audioPaths, {
  required bool fromFolderScan,
}) async => (await resolveAudiobookLocalFiles(
  audioPaths,
  fromFolderScan: fromFolderScan,
)).isNotEmpty;

/// 删除这条记录的用户原件，逐条结果原样回传（失败不吞、不抛）。
/// 调用方负责记 ErrorLog 并把失败条数告诉用户——最常见的失败就是「这本正在播放」。
Future<LocalFileDeleteReport> deleteAudiobookLocalFiles(
  List<String>? audioPaths, {
  required bool fromFolderScan,
}) async => deleteLocalFiles(
  await resolveAudiobookLocalFiles(audioPaths, fromFolderScan: fromFolderScan),
);
