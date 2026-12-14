import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// BUG-2195：AnkiDroid 并行版（`com.ichi2.anki.e` 等）支持的源码守卫。
///
/// 为什么需要守卫而不是只靠单测：这条链路的关键事实全在 **Java 源码和
/// AndroidManifest** 里，而本仓库的 Android 侧没有 JVM 单测基建（历史上同类不变式
/// 也都是用源码扫描钉的，见 `anki_native_createmodel_guard_test.dart`）。
///
/// 三条不变式：
///  1. 候选包清单与 manifest 的 `<queries>` / `<uses-permission>` **逐条对应**。
///     漏一条 = 那个并行版在 Android 11+ 上恒不可见，权限框永远不弹——正是本 bug。
///  2. 可用性判断不得回到 `AddContentApi.getAnkiDroidPackageName`（它按写死的主包
///     authority 解析）。
///  3. 我们自己发出去的 provider URI 与 `grantUriPermission` 不得写死主包。
void main() {
  final Directory javaDir = Directory(
    'android/app/src/main/java/app/fushi/reader',
  );
  String java(String name) =>
      maskComments(File('${javaDir.path}/$name').readAsStringSync());
  String javaRaw(String name) =>
      File('${javaDir.path}/$name').readAsStringSync();

  final String manifest = File(
    'android/app/src/main/AndroidManifest.xml',
  ).readAsStringSync();

  /// 从 `AnkiDroidTarget.CANDIDATE_PACKAGES` 里把候选包名读出来。
  List<String> candidatePackages() {
    final String source = java('AnkiDroidTarget.java');
    final int start = source.indexOf('CANDIDATE_PACKAGES');
    expect(
      start,
      greaterThan(-1),
      reason: 'AnkiDroidTarget 必须有 CANDIDATE_PACKAGES 清单',
    );
    final int open = source.indexOf('{', start);
    final int close = source.indexOf('}', open);
    final String body = source.substring(open + 1, close);
    final List<String> packages = <String>[];
    for (final String raw in body.split(',')) {
      final String entry = raw.trim();
      if (entry.isEmpty) continue;
      if (entry == 'MAIN_PACKAGE') {
        packages.add('com.ichi2.anki');
        continue;
      }
      if (entry == 'KUMA3_PACKAGE') {
        final RegExpMatch? kuma3 = RegExp(
          r'KUMA3_PACKAGE\s*=\s*"([^"]+)"',
        ).firstMatch(source);
        expect(kuma3, isNotNull, reason: 'KUMA3_PACKAGE 必须是字面量常量');
        packages.add(kuma3!.group(1)!);
        continue;
      }
      final RegExpMatch? m = RegExp(
        r'MAIN_PACKAGE\s*\+\s*"([^"]+)"',
      ).firstMatch(entry);
      expect(m, isNotNull, reason: '看不懂的候选项：$entry');
      packages.add('com.ichi2.anki${m!.group(1)}');
    }
    return packages;
  }

  test('并行版后缀必须小写（BUG-2370）', () {
    // 上游 tools/parallel-package-release.sh：
    //   LCBUILD=`tr '[:upper:]' '[:lower:]' <<< $BUILD`
    //   ./gradlew ... -PcustomSuffix="$LCBUILD" -PcustomName="AnkiDroid.$BUILD"
    // 显示名大写（用户看到的图标写着 AnkiDroid.E），包名后缀小写
    // （com.ichi2.anki.e）。Android 包名大小写敏感，照着图标名写大写后缀 =
    // 这些候选一条都匹配不上，用户装着并行版却一直被告知「未安装 AnkiDroid」。
    // BUG-2195 首版就是这么写的，而当时的守卫只钉「候选表 ↔ manifest 一致」，
    // 两边一起大写就一起错过去了——所以这条不变式必须单独钉。
    for (final String pkg in candidatePackages()) {
      expect(
        pkg,
        pkg.toLowerCase(),
        reason:
            '$pkg 含大写：上游 applicationIdSuffix 恒为小写，'
            '大写后缀的 AnkiDroid 从未发布过，这条候选永远匹配不到任何安装',
      );
    }
  });

  test('候选包清单非空，且主包排第一', () {
    final List<String> packages = candidatePackages();
    expect(
      packages.length,
      greaterThanOrEqualTo(6),
      reason: '至少要覆盖主包 + 官方并行版 a–e',
    );
    for (final String suffix in <String>['a', 'b', 'c', 'd', 'e']) {
      expect(
        packages,
        contains('com.ichi2.anki.$suffix'),
        reason: '官方 parallel-package-release.sh 发布的就是这五个包名',
      );
    }
    expect(
      packages.first,
      'com.ichi2.anki',
      reason: '同时装了主包和并行版时，主包必须先命中（与修复前行为一致）',
    );
    expect(packages.toSet().length, packages.length, reason: '候选不得重复');
  });

  test('改版 AnkiDroid：kuma3 Anki 的 release 包名在候选里（反馈 f8ING_Sh_m）', () {
    // 上游 Pedrubik2000/kuma3-anki-app 的 AnkiDroid/build.gradle：
    //   androidComponents.onVariants(selector().withBuildType("release")) {
    //     variant.applicationId.set("io.github.pedrubik2000.kuma3") }
    // provider / 权限沿用 ${applicationId}.flashcards / .permission.READ_WRITE_DATABASE。
    final List<String> packages = candidatePackages();
    expect(packages, contains('io.github.pedrubik2000.kuma3'));
    expect(
      packages.indexOf('io.github.pedrubik2000.kuma3'),
      greaterThan(packages.indexOf('com.ichi2.anki')),
      reason: '同时装了官方 AnkiDroid 和改版时，官方主包仍先命中',
    );
  });

  test('每个候选包都在 manifest 的 <queries> 里声明了包可见性', () {
    for (final String pkg in candidatePackages()) {
      expect(
        manifest.contains('<package android:name="$pkg" />'),
        isTrue,
        reason:
            '$pkg 没有 <queries> 声明：Android 11+ 上 resolveContentProvider '
            '查不到它，isApiAvailable 恒 false，权限框一次都不会弹',
      );
    }
  });

  test('每个候选包的读写权限都单独声明了', () {
    for (final String pkg in candidatePackages()) {
      expect(
        manifest.contains(
          '<uses-permission android:name="$pkg.permission.READ_WRITE_DATABASE"/>',
        ),
        isTrue,
        reason:
            '$pkg 定义的是它自己那个带后缀的权限；只声明主包那一个时，'
            '即便包可见，requestPermissions 也会静默判拒',
      );
    }
  });

  test('可用性判断不得回到写死主包 authority 的 getAnkiDroidPackageName', () {
    final String helper = java('AnkiDroidHelper.java');
    expect(
      helper.contains('AnkiTargetAccess.resolve('),
      isTrue,
      reason: 'isApiAvailable 必须走跨进程一致的逐候选探测',
    );
    expect(
      helper.contains('AddContentApi.getAnkiDroidPackageName'),
      isFalse,
      reason: '它只认写死的 com.ichi2.anki.flashcards，并行版恒 null',
    );
  });

  test('权限名按解析出的目标拼，单次请求锁定同一权限名且不用 AAR 写死常量', () {
    final String helper = java('AnkiDroidHelper.java');
    expect(helper.contains('readWritePermission()'), isTrue);
    // 三个用到权限名的地方（检查 / 申请 / rationale）都保留按目标派生，并提供
    // 显式权限名重载供单次请求全程锁定同一权限名。
    expect(
      RegExp(r'readWritePermission\(\)').allMatches(helper).length,
      greaterThanOrEqualTo(4),
      reason:
          'checkSelfPermission / requestPermissions / '
          'shouldShowRequestPermissionRationale 三处 + 定义本身',
    );
    expect(helper.contains('isPermissionRequestable('), isTrue);
  });

  test('grantUriPermission 授给解析出的包，不写死主包', () {
    final String handler = java('AnkiChannelHandler.java');
    expect(
      handler.contains('context.grantUriPermission("com.ichi2.anki"'),
      isFalse,
      reason: '写死主包时并行版拿不到媒体 URI 的读权限，插入必失败',
    );
    expect(
      handler.contains('grantUriPermission(mediaTarget.packageName'),
      isTrue,
    );
  });

  test('所有 flashcards ContentProvider URI 都收口在 AnkiUris 集中绑定 authority', () {
    final String handler = java('AnkiChannelHandler.java');
    final String uris = java('AnkiUris.java');
    final Iterable<RegExpMatch> inserts = RegExp(
      r'resolver\.insert\(|contentResolver\.insert\(',
    ).allMatches(handler);
    expect(inserts.isNotEmpty, isTrue);
    expect(
      handler.contains('AnkiUris.media(mediaTarget)'),
      isTrue,
      reason: 'AnkiMedia.CONTENT_URI 必须经 AnkiUris 重挂 authority',
    );
    expect(
      uris.contains('.rebase(FlashCardsContract.AnkiMedia.CONTENT_URI)'),
      isTrue,
    );

    // 强守卫：除 AnkiUris.java 与 AddContentApiProvider.deleteNote 外，任何生产
    // Java/Kotlin 文件都不得直接引用裸 FlashCardsContract.*.CONTENT_*URI* 常量。
    final RegExp bareContractUri = RegExp(
      r'FlashCardsContract\.\w+\.CONTENT_\w*URI\w*',
    );
    final List<String> offenders = <String>[];
    for (final File file
        in Directory('android/app/src/main')
            .listSync(recursive: true)
            .whereType<File>()
            .where(
              (File f) => f.path.endsWith('.java') || f.path.endsWith('.kt'),
            )) {
      final String norm = file.path.replaceAll(r'\', '/');
      if (norm.endsWith('/AnkiUris.java') ||
          norm.endsWith('/AddContentApiProvider.java')) {
        continue;
      }
      final String stripped = maskComments(file.readAsStringSync());
      for (final RegExpMatch m in bareContractUri.allMatches(stripped)) {
        offenders.add('$norm: ${m.group(0)}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '禁止绕过 AnkiUris 直接使用裸 FlashCardsContract URI 常量（会静默落回官方主包）：\n'
          '${offenders.join('\n')}',
    );
  });

  test('所有生产目标解析都经 AnkiTargetAccess（跨进程一致，不绕过主进程状态）', () {
    final RegExp directTargetCall = RegExp(
      r'AnkiDroidTarget\.(resolve|preferredPackage|setPreferredPackage)\(',
    );
    final List<String> offenders = <String>[];
    for (final File file
        in Directory('android/app/src/main')
            .listSync(recursive: true)
            .whereType<File>()
            .where(
              (File f) => f.path.endsWith('.java') || f.path.endsWith('.kt'),
            )) {
      final String norm = file.path.replaceAll(r'\', '/');
      if (norm.endsWith('/AnkiDroidTarget.java') ||
          norm.endsWith('/AnkiTargetAccess.java') ||
          norm.endsWith('/AnkiTargetStateProvider.java')) {
        continue;
      }
      final String stripped = maskComments(file.readAsStringSync());
      for (final RegExpMatch m in directTargetCall.allMatches(stripped)) {
        offenders.add('$norm: ${m.group(0)}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '辅助进程直读 SharedPreferences 不会同步主进程切换；所有调用方必须经 AnkiTargetAccess：\n'
          '${offenders.join('\n')}',
    );
  });

  test(
    'manifest 中 Anki 权限与 queries 位于 <application> 之前，且目标状态 provider 不导出',
    () {
      final int appIdx = manifest.indexOf('<application');
      final int queriesIdx = manifest.indexOf('<queries>');
      final int kumaPermIdx = manifest.indexOf(
        'io.github.pedrubik2000.kuma3.permission.READ_WRITE_DATABASE',
      );
      expect(appIdx, greaterThan(0));
      expect(queriesIdx, greaterThan(0));
      expect(kumaPermIdx, greaterThan(0));
      expect(kumaPermIdx, lessThan(appIdx));
      expect(queriesIdx, lessThan(appIdx));
      expect(
        manifest.contains('android:name=".AnkiTargetStateProvider"'),
        isTrue,
      );
      expect(
        manifest.contains(
          r'android:authorities="${applicationId}.anki_target_state"',
        ),
        isTrue,
      );
      final RegExpMatch? providerTag = RegExp(
        r'<provider\b[^>]*android:name="\.AnkiTargetStateProvider"[^>]*/>',
        dotAll: true,
      ).firstMatch(manifest);
      expect(
        providerTag,
        isNotNull,
        reason: '未找到 .AnkiTargetStateProvider 声明标签',
      );
      expect(
        providerTag!.group(0),
        contains('android:exported="false"'),
        reason: '跨进程目标状态 provider 必须显式声明 android:exported="false"',
      );
      expect(
        providerTag.group(0),
        isNot(contains('android:exported="true"')),
        reason: '跨进程目标状态 provider 绝不可对外导出',
      );
    },
  );

  test('两个 provider 实现都存在，主包那条仍是纯委托', () {
    expect(
      File('${javaDir.path}/AddContentApiProvider.java').existsSync(),
      isTrue,
    );
    expect(
      File('${javaDir.path}/DirectAnkiProvider.java').existsSync(),
      isTrue,
    );
    final String delegating = java('AddContentApiProvider.java');
    // 纯委托的判据：没有 ContentResolver、没有 Cursor —— 一旦有人在这里写逻辑，
    // 「支持并行版不碰主包路径」这条保证就没了。
    // 唯一例外：上游 AddContentApi 没有删笔记的方法，deleteNote 只能对 AAR 编译进去
    // 的 Note.CONTENT_URI 发一次直白的 delete——authority 仍是 AAR 常量，不加逻辑。
    // 查询 / 插入 / 更新一律不许绕过 AddContentApi。
    expect(
      RegExp(r'resolver\.(?!delete\()').hasMatch(delegating),
      isFalse,
      reason: '主包实现必须是对 AddContentApi 的直白转发，不许有自己的查询逻辑',
    );
    expect(RegExp(r'resolver\.delete\(').allMatches(delegating).length, 1);
    expect(
      delegating.contains('FlashCardsContract.Note.CONTENT_URI'),
      isTrue,
      reason: '删笔记只能打 AAR 自带的主包 authority，不许自己拼',
    );
    expect(delegating.contains('Cursor'), isFalse);
  });

  test('并行版实现不得残留写死的主包 authority', () {
    final String direct = javaRaw('DirectAnkiProvider.java');
    // 注释里允许出现（说明为什么要有这个类），代码里不许。
    final String code = java('DirectAnkiProvider.java');
    expect(code.contains('com.ichi2.anki.flashcards'), isFalse);
    expect(code.contains('AnkiUris.'), isTrue);
    expect(
      direct.contains('FIELD_SEPARATOR'),
      isTrue,
      reason: 'Anki 的字段分隔符是 0x1f，必须有单一常量而不是散落的字面量',
    );
  });
}
