/// 宿主装配里的一个「可以不给」的槽位（架构重构 A4，审计 host-assembly-nullable-hooks /
/// engine-global-host-bindings）。
///
/// 以前这类装配点是可空参数 / 可写的顶层变量：`null` 同时表示「这一侧不适用」「还没接」「忘了」，
/// 编译器与测试都分不出来，app 与服务端两份装配清单只能靠人对齐（BUG-2815、BUG-5160）。现在每个槽位
/// 都是 required 的 [HostSlot]：装配方必须在三种里明说一种——
///
/// - [HostProvided]：接了，带上实现；
/// - [HostNotApplicable]：这一侧没有这件事（写明原因）；
/// - [HostNotYetWired]：该接而没接，写明跟踪它的文档 / BUG。
///
/// 新增一个槽位时两处装配都编不过。非 [HostProvided] 的槽位由装配对象列出来，`docs/agent/
/// server-parity-gaps.md` 的钩子表就是从它生成的（守卫见各宿主的 `host_assembly_parity_doc_test`）。
library;

/// 标在**装配类**上：宿主把依赖交进来的那个类（装配对象、模块表、各自持有依赖的模块类）。
///
/// 标了它的类由 `host_assembly_shape_guard_test.dart` 按形状守着：每个构造器的每个参数都是 required、
/// 类型不可空、没有缺省值；没有工厂构造器；没有可空的 final 字段；没有 setter 与非 final 字段。也就是
/// 「可以不给」只有 [HostSlot] 一种写法——再按老办法加一个可空可选钩子，守卫就红。
const HostAssemblyShape hostAssembly = HostAssemblyShape();

final class HostAssemblyShape {
  const HostAssemblyShape();
}

sealed class HostSlot<T extends Object> {
  const HostSlot();

  /// 接了就是它，否则 null。
  T? get valueOrNull => switch (this) {
    HostProvided<T>(:final T value) => value,
    HostNotApplicable<T>() || HostNotYetWired<T>() => null,
  };

  /// 接没接。
  bool get isProvided => this is HostProvided<T>;

  /// 接了就换成 [convert] 给的槽位，没接的原因原样带过去（宿主用工厂槽位拼出实例槽位时用）。
  HostSlot<R> flatMap<R extends Object>(
    HostSlot<R> Function(T value) convert,
  ) => switch (this) {
    HostProvided<T>(:final T value) => convert(value),
    HostNotApplicable<T>(:final String reason) => HostNotApplicable<R>(reason),
    HostNotYetWired<T>(:final String tracking) => HostNotYetWired<R>(tracking),
  };

  /// 接了就换成 [convert] 的结果，没接的原因原样带过去。
  HostSlot<R> map<R extends Object>(R Function(T value) convert) =>
      flatMap<R>((T value) => HostProvided<R>(convert(value)));
}

/// 已接。
final class HostProvided<T extends Object> extends HostSlot<T> {
  const HostProvided(this.value);

  final T value;

  @override
  String toString() => 'HostProvided<$T>';
}

/// 这一侧不适用。[reason] 写给读钩子表的人看（一句话）。
final class HostNotApplicable<T extends Object> extends HostSlot<T> {
  const HostNotApplicable(this.reason);

  final String reason;

  @override
  String toString() => 'HostNotApplicable<$T>($reason)';
}

/// 该接而没接。[tracking] 是跟踪它的文档 / BUG / 拍板台条目。
final class HostNotYetWired<T extends Object> extends HostSlot<T> {
  const HostNotYetWired(this.tracking);

  final String tracking;

  @override
  String toString() => 'HostNotYetWired<$T>($tracking)';
}

/// 一个槽位在钩子表里的一行。构造器收 `HostSlot`，按 `fushi_host_assembly_shape` 一样守形状（全
/// required、不可空、构造后不可改）。
@hostAssembly
final class HostSlotEntry {
  const HostSlotEntry(this.name, this.slot);

  /// 槽位名（与装配对象的字段同名）。
  final String name;
  final HostSlot<Object> slot;
}

/// 把一组槽位里没接的那些渲染成 Markdown 表（`docs/agent/server-parity-gaps.md` 的生成段）。全都接了
/// 时给一行说明，表不会空着。[keyHeader] 是第一列的列名（钩子表是「槽位」，操作表是「操作」）。
String renderHostSlotGapTable(
  Iterable<HostSlotEntry> entries, {
  String keyHeader = '槽位',
}) {
  final StringBuffer out = StringBuffer()
    ..writeln('| $keyHeader | 状态 | 说明 |')
    ..writeln('|---|---|---|');
  int gaps = 0;
  for (final HostSlotEntry e in entries) {
    final String state;
    final String note;
    switch (e.slot) {
      case HostProvided<Object>():
        continue;
      case HostNotApplicable<Object>(:final String reason):
        state = '不适用';
        note = reason;
      case HostNotYetWired<Object>(:final String tracking):
        state = '未接';
        note = tracking;
    }
    gaps++;
    out.writeln('| `${e.name}` | $state | ${note.replaceAll('|', r'\|')} |');
  }
  if (gaps == 0) out.writeln('| — | 全部已接 | — |');
  return out.toString();
}

/// 文档里一段生成内容的起止标记。
String hostSlotDocBegin(String block) => '<!-- BEGIN GENERATED: $block -->';
String hostSlotDocEnd(String block) => '<!-- END GENERATED: $block -->';

/// 把 [document] 里 [block] 那一段换成 [body]（守卫与重新生成共用）。没有这段标记时抛。
String replaceHostSlotDocBlock(String document, String block, String body) {
  final String begin = hostSlotDocBegin(block);
  final String end = hostSlotDocEnd(block);
  final int from = document.indexOf(begin);
  final int to = document.indexOf(end);
  if (from < 0 || to < from) {
    throw StateError('文档里找不到生成段标记：$begin … $end');
  }
  return '${document.substring(0, from + begin.length)}\n'
      '${body.trimRight()}\n'
      '${document.substring(to)}';
}
