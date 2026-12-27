import 'dart:io';

import 'package:test/test.dart';

/// 新 checkout / 新 worktree 里 `fushi/android` 下的 gradle 任务要能直接跑。
///
/// 起因（2026-11-20 统计本机 11-15～11-20 的 heavy 历史与会话记录）：61 次本机
/// gradle 有 57 次失败，其中 32 次不到 5 秒就退出却合计排了 310 分钟的队。能读到
/// 原因的两类最多：
///
/// 1. `.\gradlew.bat` 不存在——Flutter 模板的 `.gitignore` 把 `gradlew` /
///    `gradlew.bat` / `gradle-wrapper.jar` 排除在库外，只有跑过
///    `flutter build apk` 的 checkout 才有；新 worktree 一个都没有，文档里写的
///    `.\gradlew.bat :app:assembleRelease` / `:app:testDebugUnitTest` 必然找不到。
/// 2. 原生库缺库检查（现在的 `:app:checkFushiNativeLibs`）挂在 `preBuild` 上——JVM 单测和纯编译任务也被
///    「缺 Android 预编译 .so」拦下，而开发机的 worktree 从不带这些 .so。
///
/// 所以 wrapper 入库，硬依赖检查只拦「把 .so 收进包」的任务（缺库仍出不了包，
/// 由 `native_crate_registry_guard_test.dart` 按原生库登记表钉住）。
void main() {
  String read(String path) =>
      File(path).readAsStringSync().replaceAll('\r\n', '\n');

  test('gradle wrapper 入库：新 worktree 不必先跑 flutter build 才有 gradlew', () {
    for (final String path in <String>[
      'android/gradlew',
      'android/gradlew.bat',
      'android/gradle/wrapper/gradle-wrapper.jar',
      'android/gradle/wrapper/gradle-wrapper.properties',
    ]) {
      expect(File(path).existsSync(), isTrue, reason: '$path 必须入库');
    }
    final List<String> ignored = read('android/.gitignore')
        .split('\n')
        .map((String l) => l.trim())
        .where((String l) => l.isNotEmpty && !l.startsWith('#'))
        .toList();
    for (final String rule in <String>[
      'gradlew',
      '/gradlew',
      'gradlew.bat',
      '/gradlew.bat',
      'gradle-wrapper.jar',
    ]) {
      expect(
        ignored,
        isNot(contains(rule)),
        reason: 'android/.gitignore 不得再排除 wrapper（$rule）',
      );
    }
  });

  test('原生库硬依赖检查不挂 preBuild：JVM 单测与纯编译不需要预编译 .so', () {
    final String gradle = read('android/app/build.gradle');
    expect(gradle, isNot(contains('task.name == "preBuild"')));
    final int hook = gradle.indexOf(
      'if (task.name.startsWith("merge") && '
      'task.name.endsWith("JniLibFolders")) {',
    );
    expect(hook, greaterThanOrEqualTo(0));
    final int end = gradle.indexOf('\n    }', hook);
    final String body = gradle.substring(hook, end);
    // 每个出包变体（Debug 也算）都查登记表里 required: always 的库；检查必须是任务（排在
    // ensureFushiAndroidNative 之后）：早先在 gradle.taskGraph.whenReady 里查，任何任务都还没跑，
    // 自动备库永远来不及。
    expect(body, contains('task.dependsOn(checkFushiNativeLibs)'));
    final int ready = gradle.indexOf('gradle.taskGraph.whenReady');
    expect(ready, greaterThanOrEqualTo(0));
    final String readyBody = gradle.substring(
      ready,
      gradle.indexOf('\n}\n', ready),
    );
    expect(readyBody, isNot(contains('WebCore')));
  });

  test('缺库时 gradle 自己备库：缺库检查都先跑 ensureFushiAndroidNative', () {
    final String gradle = read('android/app/build.gradle');
    expect(gradle, contains('tasks.register("ensureFushiAndroidNative")'));
    expect(gradle, contains("file('../../../tool/native_libs.ps1')"));
    // 每次都交给 native_libs.ps1 按源码戳记判，不能「库在就不管」：check 只看文件在不在，
    // 源码变了的旧 .so 会被静默打进包（合 #3951 时 fushi_compute 就是这样）。
    final int ensure = gradle.indexOf(
      'tasks.register("ensureFushiAndroidNative")',
    );
    final String ensureBody = gradle.substring(
      ensure,
      gradle.indexOf('\n}\n', ensure),
    );
    expect(ensureBody, isNot(contains('.isFile()')));
    expect(ensureBody, isNot(contains('if (!missing)')));
    expect(gradle, contains("'-Android', '-Abis', abis.join(',')"));
    expect(
      gradle,
      contains(
        '[checkFushiNativeLibs, checkFushiReleaseNativeLibs].each { check ->\n'
        '    check.configure { dependsOn(ensureFushiAndroidNative) }',
      ),
    );
    // gradle 查的与脚本备的是同一组库：都读登记表（脚本 --android-local，gradle 读 crates.json
    // 的 platforms.android.required），由 native_crate_registry_guard_test 钉住。
    final String script = read('../tool/native_libs.ps1');
    expect(
      script,
      contains(
        'Install-NativeCrates -Android -Crates '
        "(Select-NativeCrates -Filter @('--android-local'))",
      ),
    );
    // Select-NativeCrates 就是登记表那一组；只有 -Crates 点名才会少备，gradle 不点名。
    expect(
      script,
      contains(
        r'foreach ($crate in (Get-NativeCrateList -Filter $Filter)) {'
        '\n'
        r'        if ($Crates.Count -eq 0 -or $Crates -contains $crate) '
        r'{ Write-Output $crate }',
      ),
    );
    expect(ensureBody, isNot(contains('-Crates')));
    expect(script, contains('[switch]\$Android'));
  });

  // BUG-5932：`flutter build apk` 不显示 Gradle 的 lifecycle 日志，native_libs.ps1 说出的失败原因
  // （缺哪个工具、哪个 crate 编不过）以前只剩一句笼统的「要 Rust + cargo-ndk + NDK」。
  test('备库失败时，报错里带着 native_libs.ps1 的最后一段输出', () {
    final String gradle = read('android/app/build.gradle');
    final int ensure = gradle.indexOf(
      'tasks.register("ensureFushiAndroidNative")',
    );
    final int end = gradle.indexOf('\n}\n', ensure);
    expect(ensure, greaterThan(0));
    expect(end, greaterThan(ensure));
    // 下面几处都按位置落在 ensureFushiAndroidNative 这个任务块里（不切片）。
    // 每行既照常打日志，也进尾部缓冲……
    expect(
      gradle.indexOf('tail.addLast(line)', ensure),
      inExclusiveRange(ensure, end),
    );
    // ……失败时缓冲进异常消息。
    final int thrown = gradle.indexOf('throw new GradleException(', ensure);
    expect(thrown, inExclusiveRange(ensure, end));
    expect(
      gradle.indexOf("tail.join('\\n')", thrown),
      inExclusiveRange(thrown, end),
    );
  });

  // BUG-5932：fushi_music 的 Android 构建要本机 libclang（bindgen；Windows 版 NDK 不带）。缺了要在
  // 编译前就说清楚，而不是让 cargo 编完一长串依赖后死在 rquickjs-sys 的 build script 里。
  test('fushi_music 的 Android 构建在调 cargo 之前先找 libclang', () {
    final String script = read('../native/fushi_music/build_android_so.ps1');
    final int find = script.indexOf(r'$libclangDir = Find-Libclang');
    final int cargo = script.indexOf(r'& cargo @cargoArgs');
    expect(find, greaterThan(0));
    expect(cargo, greaterThan(find));
    expect(script, contains('winget install LLVM.LLVM'));
    expect(script, contains('LIBCLANG_PATH'));
  });
}
