/// 本机库的远端来源（互联 host 的 live 库 / 云盘备份目录）**并存**的唯一规则
/// （拍板台 pr4581-remote-sources，2026-11-28 拍 coexist）。
///
/// 此前书架与视频库各自写了一份「有互联就只用互联，没有才回退云盘」：同时配了互联
/// 和云盘的人，云盘上那些 host 没有的书 / 视频在书架、视频库里都看不到。现在两边
/// 都经这里拿来源：两个来源各自独立解析（并行，各做一次鉴权恢复），能用的全部返回，
/// 顺序就是优先级——互联在前（流播 / 续传 / 跨端断点是云盘的超集），云盘在后。同一
/// 条目出现在两边时由调用方的合并层按这个顺序只留前者（书架见
/// `mergeRemoteBookListings`，视频库见 `mergeRemoteVideoListings`）。
library;

/// 一个来源解析时抛出的错误（连同栈），见 [OwnLibraryRemoteSources.failures]。
typedef OwnLibraryRemoteSourceFailure = ({Object error, StackTrace stack});

/// [resolveOwnLibraryRemoteSources] 的结果。
final class OwnLibraryRemoteSources<T extends Object> {
  const OwnLibraryRemoteSources({
    required this.sources,
    required this.failures,
  });

  /// 此刻能用的来源，按优先级（互联 > 云盘）排好。
  final List<T> sources;

  /// 解析时抛错的来源（各自独立：一个来源解析失败不连坐另一个）。由调用方决定怎么
  /// 呈现——书架记成「有来源拉取失败」，视频库原样抛出。
  final List<OwnLibraryRemoteSourceFailure> failures;

  /// 有失败就把第一个原样抛出（带原栈），否则返回 [sources]。给不区分「部分失败」的
  /// 调用方用。
  List<T> sourcesOrThrow() {
    if (failures.isNotEmpty) {
      Error.throwWithStackTrace(failures.first.error, failures.first.stack);
    }
    return sources;
  }
}

/// 解析本机库的远端来源，按优先级（互联 > 云盘）返回当前能用的那些。
///
/// [interconnect] / [cloud] 各自返回 null = 这个来源此刻不可用（开关关着 / 未配对 /
/// 鉴权失败）；抛错记进 [OwnLibraryRemoteSources.failures]，不影响另一个来源。两者
/// 互不依赖，并行解析。
Future<OwnLibraryRemoteSources<T>>
resolveOwnLibraryRemoteSources<T extends Object>({
  required Future<T?> Function() interconnect,
  required Future<T?> Function() cloud,
}) async {
  final List<OwnLibraryRemoteSourceFailure> failures =
      <OwnLibraryRemoteSourceFailure>[];
  Future<T?> guarded(Future<T?> Function() resolve) async {
    try {
      return await resolve();
    } catch (error, stack) {
      failures.add((error: error, stack: stack));
      return null;
    }
  }

  final List<T?> resolved = await Future.wait<T?>(<Future<T?>>[
    guarded(interconnect),
    guarded(cloud),
  ]);
  return OwnLibraryRemoteSources<T>(
    sources: <T>[?resolved[0], ?resolved[1]],
    failures: failures,
  );
}
