import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';
import '../helpers/workflow_yaml.dart';

void main() {
  const String desktop = 'release-desktop.yml';
  const String validation = 'build-multiplatform.yml';
  const String android = 'release.yml';

  String androidChannel() => workflowDirectSteps(
    android,
    'build',
  ).stepRun('Resolve Android release channel');

  String readAndroidBuildGradle() {
    final File file = File('android/app/build.gradle');
    expect(
      file.existsSync(),
      isTrue,
      reason: 'expected build.gradle at ${file.absolute.path}',
    );
    return file.readAsStringSync();
  }

  String readRepositoryTool(String relativePath) {
    final File file = File('../tool/$relativePath');
    expect(
      file.existsSync(),
      isTrue,
      reason: 'expected tool at ${file.absolute.path}',
    );
    return file.readAsStringSync();
  }

  test('Android release workflow bounds and diagnoses APK build hangs', () {
    final List<YamlMap> steps = workflowDirectSteps(android, 'build');
    const String debug = 'Build release-signed debug-channel APK';
    const String split = 'Build release APK (split per ABI)';
    const String before = 'Collect Android release build diagnostics';
    const String after = 'Collect Android post-build diagnostics';
    final String debugChannelBuild = steps.stepRun(debug);
    final String splitReleaseBuild = steps.stepRun(split);
    final String preBuildDiagnostics = steps.stepRun(before);
    final String postBuildDiagnostics = steps.stepRun(after);
    expect(workflowJob(android, 'build')['timeout-minutes'], 120);
    expect(
      steps.namedStep(
        'Build embedded libtorrent Android .so (vcpkg)',
      )['timeout-minutes'],
      90,
    );
    for (final String name in <String>[debug, split]) {
      final YamlMap node = steps.namedStep(name);
      expect(node['timeout-minutes'], isPositive);
      expect(
        ciConditionConjuncts(node['if'] as String),
        containsAll(<String>[
          "inputs.mode == 'release'",
          "steps.key_properties.outcome == 'success'",
        ]),
      );
      final String step = node['run'] as String;
      expect(step, contains('flutter --verbose build apk'));
      expect(
        step,
        contains(
          '--build-name '
          '"\${{ steps.channel.outputs.build_version_name }}"',
        ),
      );
      expect(
        step,
        contains(
          '--build-number '
          '"\${{ steps.channel.outputs.android_build_number }}"',
        ),
      );
    }

    expect(debugChannelBuild, contains('--release'));
    expect(debugChannelBuild, isNot(contains('--split-per-abi')));
    expect(splitReleaseBuild, contains('--split-per-abi --release'));

    // TODO-841: push/debug 通道只打 arm64-only 瘦身（debug 包太大，正常人只用
    // arm64）；beta/formal 的 split-per-abi 必须保留全 ABI（资产名依赖全 ABI）。
    expect(
      debugChannelBuild,
      contains('--target-platform android-arm64'),
      reason: 'TODO-841: push/debug 通道只打 arm64-only 瘦身',
    );
    // 2026-11-05（run 41955804997）：一次不带 target-platform 的 split-per-abi 会让三个
    // gen_snapshot 同时跑，ubuntu-26.04 托管 runner 上被平台掐死。改成逐 ABI 串行，
    // 但三个 ABI 一个都不能少，且每次只带一个 target-platform（不许退回并发的单次调用）。
    expect(
      splitReleaseBuild,
      contains(r'for platform in "${platforms[@]}"; do'),
      reason: 'beta/formal 必须保留全 ABI：逐个编 channel 步骤给的清单',
    );
    expect(
      steps.stepRun('Resolve Android release channel'),
      contains("PLATFORMS='android-arm android-arm64 android-x64'"),
      reason: 'beta/formal 必须保留全 ABI：arm / arm64 / x64 三个都要出包',
    );
    expect(
      splitReleaseBuild,
      contains(
        'flutter --verbose build apk --split-per-abi --release '
        r'--target-platform "$platform"',
      ),
      reason: '逐 ABI 串行：一次只编一个 gen_snapshot，避免三份 AOT 并发耗尽 runner',
    );
    expect(
      'flutter --verbose build apk'.allMatches(splitReleaseBuild).length,
      1,
      reason: '只允许循环里那一条构建命令，不许再并存一次三 ABI 并发的调用',
    );
    expect(
      splitReleaseBuild,
      contains(r'for abi in "${abis[@]}"; do'),
      reason: '出包后必须逐 ABI 核对 APK 在',
    );
    expect(
      steps.stepRun('Resolve Android release channel'),
      contains("ABIS='arm64-v8a armeabi-v7a x86_64'"),
    );
    expect(
      splitReleaseBuild,
      contains('/proc/meminfo'),
      reason: 'runner 被掐时 post 步骤不跑，内存采样必须实时打进本步日志',
    );
    expect(preBuildDiagnostics, contains('free -m'));
    expect(preBuildDiagnostics, contains('df -h'));

    // BUG-3874：--target-platform 只过滤 libflutter/libapp，Flutter 插件不分包时又把
    // abiFilters 固定写回三个 ABI，调试包 459 MB 里 ~228 MB 是起不来的 v7a/x86_64。
    // 关掉 Flutter 那份、build.gradle 按 target-platform 收，出包后 CI 钉死只有 arm64。
    final String gradle = readAndroidBuildGradle();
    expect(
      gradle,
      contains('abiFilters.addAll(targetPlatform.split'),
      reason: 'BUG-3874：不分包时必须按 target-platform 收 ndk.abiFilters',
    );
    expect(
      gradle,
      contains("findProperty('split-per-abi')"),
      reason:
          'BUG-3874：--split-per-abi 时不得再设 abiFilters（AGP 不许与 splits.abi 并存）',
    );
    final String gradleProperties = File(
      'android/gradle.properties',
    ).readAsStringSync();
    expect(
      gradleProperties,
      contains('disable-abi-filtering=true'),
      reason: 'BUG-3874：不关掉 Flutter 插件那份，它会把 abiFilters 覆盖回三个 ABI',
    );
    const String checkAbi = 'Verify debug-channel APK is arm64-only';
    final YamlMap debugAbiGate = steps.namedStep(checkAbi);
    final String? selection = ciConditionSelection(
      debugAbiGate['if'] as String?,
    );
    expect(
      ciConditionConjuncts(selection!),
      unorderedEquals(<String>[
        "inputs.mode == 'release'",
        "steps.channel.outputs.build_debug_channel_apk == 'true'",
      ]),
    );
    expect(debugAbiGate['run'], contains(r'"$abis" != "arm64-v8a"'));
    expect(
      steps.stepIndex('Prepare release-signed debug-channel APK asset'),
      lessThan(steps.stepIndex(checkAbi)),
    );

    expect(preBuildDiagnostics, contains('flutter --version'));
    expect(preBuildDiagnostics, contains('dart --version'));
    expect(preBuildDiagnostics, contains('java -version'));
    expect(preBuildDiagnostics, contains('timeout 120s ./gradlew --version'));
    expect(preBuildDiagnostics, contains('build/app/outputs/flutter-apk'));
    expect(
      steps.stepIndex(before),
      lessThan(steps.stepIndex(debug)),
      reason:
          'environment/path diagnostics must finish before the build step can '
          'hang, because in-progress step logs are not reliably downloadable.',
    );

    expect(
      ciConditionConjuncts(steps.namedStep(after)['if'] as String),
      containsAll(<String>['always()', "inputs.mode == 'release'"]),
    );
    expect(
      postBuildDiagnostics,
      contains('find build/app/outputs/flutter-apk'),
    );
    expect(
      postBuildDiagnostics,
      contains('find build/app/outputs -maxdepth 5'),
    );
    expect(steps.stepIndex(split), lessThan(steps.stepIndex(after)));
  });

  test('build-multiplatform Android appSmoke removes aliyun mirrors first', () {
    final List<YamlMap> steps = workflowDirectSteps(validation, 'android');
    const String clean = 'Remove aliyun mirrors from gradle files';
    final String removeAliyunMirrors = steps.stepRun(clean);
    const String smoke = 'Run Android comprehensive automation contract';
    final String appSmoke = steps.namedStep(smoke)['with']['script'] as String;
    expect(steps.namedStep(clean)['working-directory'], 'fushi/android');
    expect(
      removeAliyunMirrors,
      contains('sed -i "/maven.*aliyun/d" build.gradle'),
    );
    expect(
      removeAliyunMirrors,
      contains('sed -i "/maven.*aliyun/d" settings.gradle'),
    );
    expect(appSmoke, contains('--platform=android --only=appSmoke'));
    expect(
      steps.stepIndex('Flutter pub get'),
      lessThan(steps.stepIndex(clean)),
    );
    expect(steps.stepIndex(clean), lessThan(steps.stepIndex(smoke)));
  });

  test(
    'build-multiplatform Android emulator gets KVM access before appSmoke',
    () {
      final List<YamlMap> steps = workflowDirectSteps(validation, 'android');
      const String kvm = 'Enable KVM group permissions';
      expect(
        steps.stepIndex(kvm),
        lessThan(
          steps.stepIndex('Run Android comprehensive automation contract'),
        ),
      );
      final String enableKvm = steps.stepRun(kvm);

      // Pin the rule itself, not just the step name: on the hosted runner
      // /dev/kvm exists but the `runner` user is not in the `kvm` group, so the
      // emulator probe fails and the AVD boots under software TCG (measured:
      // boot 316s..704s against a 600s timeout, in-app frames 90s..214s).
      // Dropping any of these lines silently restores that starvation.
      expect(enableKvm, contains('/etc/udev/rules.d/99-kvm4all.rules'));
      expect(enableKvm, contains('KERNEL=="kvm"'));
      expect(enableKvm, contains('GROUP="kvm"'));
      // 0666 is load-bearing: with 0660 the runner user would additionally have
      // to join the kvm group, and a mid-job `usermod -aG` does not take effect
      // for the already-running shell, so the emulator would still see EACCES.
      expect(enableKvm, contains('MODE="0666"'));
      expect(enableKvm, contains('sudo udevadm control --reload-rules'));
      expect(enableKvm, contains('sudo udevadm trigger --name-match=kvm'));
    },
  );

  // BUG-2088：正式版/测试版的更新公告必须真的喂进 `body`（= manifest 的 `notes`，
  // 应用内更新弹窗渲染的就是它）。此前 `BODY` 只有一行模板，实测 v2.1.1 的
  // latest-stable.json 里 notes 是「Manual formal release from … @ 4d1c8f4.」，
  // 而 GitHub 上那份正文有 3613 字——**发出去的每个正式版，弹窗里都是占位符**。
  //
  // 分别检查每条发布路径的实际 channel 脚本。复用 action 后，调用点和内部步骤同名。
  test('BUG-2088：每个 channel step 都把真实公告喂进 body', () {
    const String notesRead =
        r'if [ -f "$NOTES_FILE" ]; then BODY="$(cat "$NOTES_FILE")"; fi';
    const String notesFileDef =
        r'NOTES_FILE="docs/release-notes/${VERSION}.md"';
    const String releaseBodyFirst = r'BODY="${RELEASE_BODY:-}"';
    for (final String job in <String>[
      'build',
      'windows',
      'macos',
      'linux',
      'ios',
      'publish',
    ]) {
      final String file = job == 'build' ? android : desktop;
      final YamlMap channel = workflowSteps(file, job).singleWhere(
        (YamlMap s) => s['id'] == 'channel' && s.containsKey('run'),
      );
      final String script = channel['run'] as String;
      expect(notesFileDef.allMatches(script).length, 1, reason: job);
      expect(
        notesRead.allMatches(script).length,
        2,
        reason: '$job: formal/beta 两档都必须读公告文件',
      );
      expect(releaseBodyFirst.allMatches(script).length, 1, reason: job);
      expect(
        channel['env']['RELEASE_BODY'],
        r'${{ github.event.release.body }}',
        reason: job,
      );
    }

    // debug 通道**有意不取**公告：滚动开发构建挂完整 changelog 会误导。
    // 反向断言——debug 那两行模板后面不许紧跟读公告。
    final String rel = androidChannel();
    final int debugAt = rel.indexOf(
      'Manual release-signed debug-channel build from',
    );
    expect(debugAt, greaterThan(-1), reason: 'debug 模板行不见了，判据锚点失效');
    final int end = rel.indexOf(';;', debugAt);
    expect(end, greaterThan(debugAt));
    expect(
      rel.indexOf(notesRead, debugAt),
      isNot(inInclusiveRange(debugAt, end - 1)),
      reason: 'debug 通道不应挂正式版 changelog',
    );
  });

  // BUG-2104：`BUILD_DEBUG_APK` 的初值是 true，每条终端通道分支都必须**显式**设它。
  // `release)`（= 手动发 GitHub Release，本仓文档里正式版的一等路径）曾是唯一漏设的
  // 那条，于是留在默认 true，上传 glob `fushi-*.apk` 把 `fushi-<ver>-<sha>-debug.apk`
  // 扫进了正式 release 的资产表和已发布的 latest-stable-fushi.json（v2.2.4 实测中招）。
  //
  // 判据钉「每条分支都显式赋值」而不是「release) 里有 false」：后者只堵住这一条腿，
  // 下一个新增的通道分支照样会继承默认值。
  test('BUG-2104：每条通道分支都显式设 BUILD_DEBUG_APK，不许继承默认值', () {
    final String workflow = androidChannel();
    final List<String> lines = const LineSplitter().convert(workflow);

    final int caseAt = lines.indexWhere(
      (String l) => l.contains(r'case "$EVENT" in'),
    );
    expect(caseAt, greaterThan(-1), reason: '找不到通道 case 块，判据锚点已失效');
    // 外层 case 的 `esac` 必须**按缩进**配对：`workflow_dispatch)` 里还有一个嵌套
    // `case "$CHANNEL" in`，取「第一个 esac」会命中内层那个，把 release) 排除在
    // 窗口之外（第一版就是这么错的，报「release) 不见了」）。
    final String caseIndent = RegExp(
      r'^\s*',
    ).firstMatch(lines[caseAt])!.group(0)!;
    final int esacAt = lines.indexWhere(
      (String l) => l == '${caseIndent}esac',
      caseAt + 1,
    );
    expect(esacAt, greaterThan(caseAt), reason: '外层通道 case 块没有收口');

    // 终端分支 = 真正决定一个通道的那些 `<label>)`；嵌套的 workflow_dispatch 只是
    // 分派器，它自己不设 BUILD_DEBUG_APK，由内层 debug|beta|formal 三条设。
    const List<String> terminal = <String>[
      'push)',
      'debug)',
      'beta)',
      'formal)',
      'release)',
    ];
    for (final String label in terminal) {
      final int at = lines.indexWhere((String l) => l.trim() == label, caseAt);
      expect(
        at,
        allOf(greaterThan(caseAt), lessThan(esacAt)),
        reason: '通道分支 $label 不见了，判据已失效',
      );
      // 分支体到下一个同缩进 `;;` 为止。
      final String pad = RegExp(r'^\s*').firstMatch(lines[at])!.group(0)!;
      // 同理，`;;` 也要按缩进配对——内层分支的 `;;` 缩进更深，裸 trim 比较会把
      // workflow_dispatch) 的分支体在内层第一个 `;;` 处提前截断。
      int end = esacAt;
      for (int i = at + 1; i < esacAt; i++) {
        if (lines[i] == '$pad  ;;') {
          end = i;
          break;
        }
      }
      final String body = lines.sublist(at, end).join('\n');
      // 自校验：切出来的分支体不是空壳（否则下面的断言在空串上恒假、报错也是错的）。
      expect(
        body.length,
        greaterThan(label.length + 10),
        reason: '$label 的分支体窗口异常小（at=$at end=$end），判据已失效',
      );
      expect(
        body,
        contains('BUILD_DEBUG_APK='),
        reason:
            '$label 没有显式设 BUILD_DEBUG_APK —— 会继承初值 true，'
            '正式版资产表里会多出一个 debug APK（BUG-2104）',
      );
    }
  });

  test('build-multiplatform gates iOS and macOS on normal PRs', () {
    final YamlMap workflow = workflowYaml(validation);
    final YamlMap triggers = workflow['on'] as YamlMap;
    expect(triggers['pull_request']['branches'], ['main', 'develop']);
    for (final YamlMap event in triggers.values.whereType<YamlMap>()) {
      expect(event['branches'], isNot(equals(['ci/**'])));
    }
    for (final String job
        in (workflow['jobs'] as YamlMap).keys.cast<String>()) {
      expect(
        workflow['jobs'][job]['if']?.toString(),
        isNot('false'),
        reason: job,
      );
      expect(
        workflowJob(validation, job)['if']?.toString(),
        isNot('false'),
        reason: job,
      );
      expect(
        workflowSteps(
          validation,
          job,
        ).map((YamlMap step) => step['if']?.toString()),
        isNot(contains('false')),
        reason: job,
      );
    }
    for (final String platform in ['macos', 'ios']) {
      expect(workflow['jobs'][platform]['with']['mode'], 'pr');
    }
    final String macosJob = workflowRuns(validation, 'macos');
    final String iosJob = workflowRuns(validation, 'ios');
    expect(macosJob, contains('flutter build macos --debug'));
    expect(iosJob, contains('flutter build ios --debug --no-codesign'));
  });

  test('desktop release workflow publishes Windows macOS and iOS assets', () {
    // PR#167 重放后 apple 拆成 macos / ios 两个并行 job，资产与 manifest 统一在
    // publish job 单点发布（mac/iOS 失败不阻塞 Windows）。守卫意图不变：三平台
    // 资产都要产出并发布。
    final String windowsJob = workflowRuns(desktop, 'windows');
    final String macosJob = workflowRuns(desktop, 'macos');
    final String iosJob = workflowRuns(desktop, 'ios');
    final List<YamlMap> publish = workflowDirectSteps(desktop, 'publish');
    final String publishJob = publish
        .map((YamlMap step) => step['with']?['files'])
        .whereType<String>()
        .join('\n');
    expect(windowsJob, contains('flutter build windows --release'));
    expect(
      workflowSteps(
        desktop,
        'windows',
      ).namedStep('Upload Windows installer artifact')['with']['path'],
      contains('fushi-*-windows-setup.exe'),
    );

    expect(macosJob, contains('flutter build macos --release'));
    expect(macosJob, contains('ditto -c -k --keepParent'));
    expect(macosJob, contains(r'fushi-${BUILD_VERSION_NAME}-macos-arm64.zip'));
    // 手动下载用的 dmg（用户 2026-10-09：zip 解压麻烦）。zip 仍是更新器吃的那份，
    // 两个都要出；未签名时 dmg 里随包放 Gatekeeper 放行说明。
    expect(macosJob, contains('hdiutil create'));
    expect(macosJob, contains(r'fushi-${BUILD_VERSION_NAME}-macos-arm64.dmg'));
    expect(macosJob, contains('xattr -dr com.apple.quarantine'));

    expect(iosJob, contains('flutter build ios --release --no-codesign'));
    expect(iosJob, contains('Payload'));
    expect(iosJob, contains(r'fushi-${BUILD_VERSION_NAME}-ios.ipa'));

    expect(publishJob, contains('fushi-*-macos-arm64.zip'));
    expect(publishJob, contains('fushi-*-macos-arm64.dmg'));
    expect(publishJob, contains('fushi-*-ios.ipa'));

    // dmg 是官网手动下载的首装形态：产出、签名公证、发布、进更新清单四处都要在。
    // 官网 Worker 只从清单挑资产，dmg 不进清单官网就拿不到；应用内自动更新
    // 仍只认 zip（MacUpdater.selectAsset 的判据，platform_updater_test 钉住）。
    expect(macosJob, contains(r'fushi-${BUILD_VERSION_NAME}-macos-arm64.dmg'));
    expect(macosJob, contains('hdiutil create'));
    expect(
      workflowSteps(desktop, 'macos').stepRun('Sign and notarize macOS dmg'),
      isNotEmpty,
    );
    expect(
      publish.namedStep(
        'Publish mirror update manifest (Apple assets)',
      )['env']['ASSET_GLOB'],
      'fushi-*-macos-arm64.zip fushi-*-macos-arm64.dmg fushi-*-ios.ipa',
      reason: '官网 macOS 默认下载 dmg，它必须随 Apple 清单发布。',
    );
  });

  test('TODO-414: Android versionCode is the monotonic git-rev-count + base, '
      'never the overflowing *1000000 formula', () {
    final String releaseWorkflow = workflowRuns(android, 'build');
    final List<YamlMap> pr = workflowDirectSteps('main.yml', 'build');
    final String mainWorkflow = workflowRuns('main.yml', 'build');
    final String buildGradle = readAndroidBuildGradle();

    // The *1000000 build number produced versionCode ~6.6e9 (int32 overflow /
    // over Android's 2.1e9 ceiling), so beta/release Android packages could not
    // be built. The Android build number must be the bare release sequence.
    expect(
      releaseWorkflow,
      isNot(contains('* 1000000')),
      reason:
          'the *1000000 build number overflows int32 / Android 2.1e9 '
          'versionCode ceiling (TODO-414)',
    );
    expect(releaseWorkflow, isNot(contains('PUBSPEC_BUILD * 1000000')));
    expect(
      releaseWorkflow,
      contains(r'ANDROID_BUILD_NUMBER=$RELEASE_SEQUENCE'),
      reason:
          'Android build number must be the bare monotonic commit count; '
          'the versionCode base is applied in build.gradle',
    );

    // main.yml validation builds must use the same monotonic sequence (full
    // history + --build-number) so debug/release versionCode matches release.yml.
    expect(
      pr.singleWhere(
        (YamlMap s) => s['id'] == 'checkout',
      )['with']['fetch-depth'],
      0,
      reason: 'shallow checkout would truncate git rev-list --count HEAD',
    );
    expect(
      pr.stepRun('Resolve shared release sequence'),
      contains(r'RELEASE_SEQUENCE=$(bash tool/release_sequence.sh)'),
    );
    // PR 只用临时证书。逐条检查实际编译命令，避免新增第二条时悄悄丢掉序号。
    final List<String> builds = pr
        .map((YamlMap s) => s['run'])
        .whereType<String>()
        .where((String run) => run.contains('flutter build apk --release'))
        .toList();
    expect(builds, isNotEmpty);
    for (final String run in builds) {
      expect(run, contains(r'--build-number "$RELEASE_SEQUENCE"'));
    }

    // TODO-921: main.yml push CI 不再编译/上传冗余的 debug APK artifact
    // （push 通道只跑 analyze/test + release-build-validation；debug 包没人装、
    // 白占 CI 构建时间）。锁住这次删除：main.yml 不得再出现 debug APK 构建。
    expect(
      mainWorkflow,
      isNot(contains('flutter build apk --debug')),
      reason:
          'TODO-921: push CI 已删除冗余 debug APK 构建，只保留 '
          'release-signed 校验构建（释放 CI 资源）',
    );

    // build.gradle owns the one-time migration floor + ceiling assertion.
    expect(
      buildGradle,
      contains('def versionCodeBase = 1000000000'),
      reason: 'one-time versionCode floor above every shipped versionCode',
    );
    expect(
      buildGradle,
      contains('def maxVersionCode = 2100000000'),
      reason: 'ceiling guard must match Android 2.1e9 limit',
    );
    expect(
      buildGradle,
      contains('output.versionCodeOverride = computed'),
      reason: 'versionCode must be the bounds-checked computed value',
    );
    expect(
      'throw new GradleException'.allMatches(buildGradle).length,
      greaterThanOrEqualTo(3),
      reason:
          'fat + split versionCode ceiling assertions must both throw '
          '(plus the pre-existing keystore guards)',
    );
  });

  test('TODO-923: beta/formal manual release channels must not build/attach the '
      'unsigned debug APK', () {
    final String workflow = androidChannel();

    // Extracts a single `case` arm body inside the workflow_dispatch channel
    // switch, e.g. the text between `<name>)` and its closing `;;`.
    String dispatchCaseBody(String name) {
      final List<String> lines = const LineSplitter().convert(workflow);
      final int start = lines.indexOf('      $name)');
      expect(start, isNonNegative, reason: name);
      final int end = lines.indexOf('        ;;', start + 1);
      expect(end, greaterThan(start), reason: name);
      return lines.getRange(start, end).join('\n');
    }

    final String betaCase = dispatchCaseBody('beta');
    final String formalCase = dispatchCaseBody('formal');

    // The case-level default at the top of the channel resolver is
    // BUILD_DEBUG_APK=true. Each release-grade channel must explicitly turn the
    // unsigned debug APK off, otherwise it inherits the default and the
    // ~314MB debug APK gets matched by the fushi-*.apk FILES glob and uploaded
    // (formal even as Latest). push) and debug) already set it false; beta) and
    // formal) must too.
    expect(
      betaCase,
      contains('BUILD_DEBUG_APK=false'),
      reason:
          'TODO-923: beta manual release must not build the unsigned '
          'debug APK (it would be attached to the beta release)',
    );
    expect(
      formalCase,
      contains('BUILD_DEBUG_APK=false'),
      reason:
          'TODO-923: formal release must not build the unsigned debug '
          'APK (it would be attached to the Latest release)',
    );
  });

  test('Windows desktop release smokes bundled ffmpeg in final bundle', () {
    final List<YamlMap> steps = workflowSteps(desktop, 'windows');
    const String name = 'Smoke test bundled ffmpeg in Windows bundle';
    final String smoke = steps.stepRun(name);
    expect(
      smoke,
      contains(r'fushi\build\windows\x64\runner\Release\ffmpeg.exe'),
      reason: 'release must test the exact ffmpeg.exe copied beside fushi.exe',
    );
    // BUG-1420: ffprobe is a second, independent executable with its own
    // consumers (embedded subtitle fonts, audio container tags). Both consumers
    // swallow a missing-binary ProcessException by design, so a bundle shipping
    // a healthy ffmpeg next to a missing/broken ffprobe degrades silently and
    // no runtime error ever surfaces. Demand the same -version gate on it.
    expect(
      smoke,
      contains(r'fushi\build\windows\x64\runner\Release\ffprobe.exe'),
      reason:
          'release must test the exact ffprobe.exe copied beside fushi.exe '
          '(BUG-1420: it was never built nor bundled, and both of its consumers '
          'degrade silently when it is absent)',
    );
    // Unified FFmpeg: the shipped binary is a full build, so the capability
    // floor and the behavioural smoke run on it directly.
    expect(
      smoke,
      contains('tool/ffmpeg-unified/verify_ffmpeg_capabilities.py'),
      reason:
          'the bundle smoke must check the capability floor the player '
          'and card mining share (tool/ffmpeg-unified/capabilities.json)',
    );
    expect(
      smoke,
      contains('tool/ffmpeg-unified/smoke-test.sh'),
      reason:
          'the final bundle smoke must exercise subtitle, GIF, frame, cover, and sentence audio commands',
    );
    expect(
      smoke,
      contains(r'& $target -version'),
      reason:
          'PowerShell must execute the copied Windows binary outside MSYS2 before installer compilation',
    );
    expect(
      smoke,
      contains(r'throw "Bundled ffmpeg failed -version'),
      reason:
          'the bundled ffmpeg -version gate must remain a hard failure; '
          'it verifies the exact binary we ship',
    );
    // TODO-652: the chocolatey fixture ffmpeg (and its 504 flakes) existed only
    // because the minimal build could not author fixtures; it must not return.
    expect(smoke, isNot(contains('choco install ffmpeg')));
    expect(
      steps.stepIndex('Build Windows release'),
      lessThan(steps.stepIndex(name)),
    );
    expect(
      steps.stepIndex(name),
      lessThan(steps.stepIndex('Compile installer (Inno Setup)')),
    );
  });

  test(
    'unified ffmpeg smoke authors its own fixtures with the shipped binary',
    () {
      final String smoke = readRepositoryTool('ffmpeg-unified/smoke-test.sh');

      expect(
        smoke,
        contains(r'FIXTURE_FFMPEG="${FIXTURE_FFMPEG:-$FFMPEG_MIN}"'),
        reason:
            'the unified FFmpeg is a full build: fixtures default to the '
            'binary under test, no external reference ffmpeg is required',
      );
      expect(
        smoke,
        isNot(contains('-c:v mpeg4')),
        reason: 'fixtures stay on the codecs the app actually emits',
      );
    },
  );
}
