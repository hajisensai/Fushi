/// 远端 JSON 文档的**唯一取值入口**。
///
/// 远端（互联 host、云盘 / WebDAV 上别的设备写的文件）回来的 JSON 是不可信输入：版本
/// 偏差、反代回的错误页、别的设备写坏的文件都可能让它形状不对。那不是本机的程序
/// 错误——取值失败一律定型成 [FormatException]（带 [context]），由同步错误边界按「这个
/// 维度 / 这一条失败」处理，其余照常；绝不能以 `TypeError` / `NoSuchMethodError`
/// （`Error`，错误边界把它当程序 bug 原样抛）冲出整轮同步。
///
/// 机制在调用形状上：解码后的文档**只**交给 [parse]，[parse] 整段跑在这里的形状边界
/// 里；`parse` 交出的值不得含原始 JSON（`Object?` / `dynamic` / 元素是它们的集合），
/// 也不得是把取值推迟到边界外的惰性值（`Iterable.map` 之类的视图、`cast` 视图、函数、
/// `Future`），否则回调外照样能下标 + `as`。这两条由 fushi_lints 规则
/// `fushi_remote_json_parse`（`packages/fushi_lints/lib/src/rules/remote_json_parse.dart`）
/// 按已解析元素钉住：远端 JSON 原语（`SyncAssetStore.getJsonAsset`、
/// `SyncBackendFileTrioMixin.readJsonById` 等）的结果只能直接交给本函数（或经
/// `SyncAssetJson.readJsonAsset`），各取值入口交出的值既不含原始 JSON 也不是惰性值。
///
/// 解析回调会把原始 JSON 交给**别的库**里的声明（`store.readJsonAsset('a',
/// Settings.fromJson)`、回调里 `Settings.fromJson(json as Map<String, Object?>)`）时，
/// 那个声明在调用处看不到体，要标 [remoteJsonParser]：规则在它自己的库里按解析回调
/// 查它（原始 JSON 与惰性值都不许流出），调用处才放行；没标的一律算流出。
T parseRemoteJson<T>(
  String context,
  Object? document,
  T Function(Object? json) parse,
) {
  try {
    return parse(document);
    // 这里接的正是「不可信远端数据形状不符」这一类，不是程序错误：[parse] 里只有
    // 对远端文档的取值。
    // ignore: avoid_catching_errors
  } on TypeError catch (e) {
    throw FormatException('$context: unexpected JSON shape ($e)');
    // ignore: avoid_catching_errors
  } on NoSuchMethodError catch (e) {
    throw FormatException('$context: unexpected JSON shape ($e)');
  }
}

/// 标记：这个声明会在别的库的解析回调里收到原始 JSON，fushi_lints
/// `fushi_remote_json_parse` 在声明处把它当解析回调查（见 [parseRemoteJson]）。
///
/// 只能标在静态分派、看得到体的声明上：顶层函数、`static` 方法、构造函数（含
/// factory）、扩展成员。
const RemoteJsonParser remoteJsonParser = RemoteJsonParser._();

/// [remoteJsonParser] 的类型。
final class RemoteJsonParser {
  const RemoteJsonParser._();
}
