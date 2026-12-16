// tests-for-changes: ci/patches/hosted/media_kit-1.2.6/**

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// BUG-6223 守卫：media_kit 补丁的事件循环不等任何可能反过来等它的东西。
///
/// 事件泵 `_callback` 串行取事件，每条都 await `_handler` 才取下一条（事件内存只在
/// 下一次 `mpv_wait_event` 前有效）。所以 `_handler` 里任何 await，只要等的东西需要
/// 后面的事件（异步读写 / 命令的回复、钩子）或是用户代码（属性监听器、钩子回调），
/// 就可能等它自己：补丁前比值订阅的监听器在 `_handler` 里被 await，音乐后端监听器
/// 里 await `getPropertyAsync('aid')`，这个 player 从此不再处理任何事件。`duration`
/// 事件里 await 的文件 I/O（回退码率）同样白白挡住整条事件流。
///
/// 规则：
/// - `_callback` 只 await 事件处理函数本身；
/// - `_handler` 唯一允许的 await 是 `idle-active` 时的 `await future`（`_create`
///   此时已收齐它等的回复，余下的辅助 isolate 注册钩子 / NativeReferenceHolder 不等
///   事件循环、不跑用户代码，见 PATCHES.md BUG-6223）；
/// - 监听器只在 `_enqueueObserverCall` 的保序链里被调用，且链里异常不断链；
/// - 钩子体只在 `_hookChain` 上跑。
void main() {
  const String patch =
      '../ci/patches/hosted/media_kit-1.2.6/lib/src/player/native';
  final String real = File('$patch/player/real.dart').readAsStringSync();
  final String initializer = File(
    '$patch/core/initializer_native_callable.dart',
  ).readAsStringSync();

  List<String> awaitsIn(String body) => RegExp(r'\bawait\b[^;]*;')
      .allMatches(maskCommentsAndStrings(body))
      .map((Match m) => m.group(0)!.replaceAll(RegExp(r'\s+'), ' '))
      .toList();

  test('the event pump awaits only the event handler', () {
    final String body = methodBody(
      initializer,
      'void _callback(Pointer<generated.mpv_handle> ctx)',
    );
    expect(body, contains('mpv.mpv_wait_event(ctx, 0)'));
    expect(awaitsIn(body), <String>[
      'await _eventCallbacks[ctx.address]?.call(event);',
    ]);
  });

  test('_handler awaits nothing but the initialization future', () {
    final String body = methodBody(
      real,
      'Future<void> _handler(Pointer<generated.mpv_event> event)',
    );
    // 切片必须盖住整个分发函数（观测分支、钩子分支都在里面），否则断言是空壳。
    expect(body, contains('MPV_FORMAT_STRING'));
    expect(body, contains('MPV_EVENT_HOOK'));
    expect(body, contains("'duration'"));
    expect(
      awaitsIn(body),
      <String>['await future;'],
      reason:
          '_handler 跑在事件泵里：await 监听器 / 回复 / 钩子 / 文件 I/O 会挡住'
          '（甚至永久堵死）后面的所有事件，改挂到 _observerChain / _hookChain 或不 await',
    );
    expect(
      maskComments(body),
      isNot(contains('fn.call(')),
      reason: '监听器只许经 _enqueueObserverCall 调用',
    );
    expect(maskComments(body), contains('_enqueueObserverCall('));
    expect(maskComments(body), contains('_hookChain = _hookChain.then('));
    expect(
      maskComments(body),
      isNot(contains('calculateBitrate(')),
      reason: '回退码率要读文件：经 _resolveFallbackBitrate 在泵外算',
    );
  });

  test('observer listeners run on the ordered chain and cannot break it', () {
    final String body = maskComments(
      methodBody(real, 'void _enqueueObserverCall('),
    );
    expect(body, contains('_observerChain = _observerChain.then('));
    expect(body, contains('try {'));
    expect(body, contains('catch ('));
    expect(body, contains('await fn.call('));
    expect(body, contains('disposed'));
    expect(body, contains('identical(observed[name], fn)'));
    // 全文件只有这一处调用监听器。
    expect(
      RegExp(r'\bfn\.call\(').allMatches(maskComments(real)).length,
      1,
      reason: '监听器只许在 _enqueueObserverCall 里调',
    );
  });

  test('fallback bitrate cache uses one key on both sides', () {
    final String code = maskComments(real);
    expect(code, isNot(contains('audioBitrateCache[uri]')));
    final String body = maskComments(
      methodBody(real, 'void _resolveFallbackBitrate('),
    );
    expect(body, contains('Media.normalizeURI(uri)'));
    expect(awaitsIn(body), isEmpty);
  });
}
