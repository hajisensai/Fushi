// 守卫：release-desktop.yml 的 Apple 签名 / TestFlight 链路不变式。
//
// 这条链路的失败模式全是「构建照样绿，但产物错了」，靠人肉 review 挡不住：
//   1. TestFlight 上传门：develop 的 push debug 通道每次都传（2026-11-02 用户拍板「每次 CI
//      自动推 TF」，取代 09-16 的「发布序列 % 3 == 0 才传」），但必须密钥齐全，缺密钥
//      时 fork 照常绿；手动 dispatch 只放行 beta / formal 与 testflight_only 的 debug，
//      普通 debug 重发不得顺手上传。
//   2. GitHub Release 的 iOS 资产必须继续是 no-codesign 包 —— 老用户用 AltStore /
//      Sideloadly 自签侧载的就是它，换成 App Store 签名包会直接打断他们。
//   3. macOS 公证要求每个可执行体都带强化运行时 + 安全时间戳。少了任一个，
//      notarytool 会在几分钟后才拒收，报错还只给 submission id。
//   4. 无人值守 runner 上少了 set-key-partition-list，codesign 会等一个永远不来的
//      钥匙串 UI 授权，表现为 job 挂死到超时。
//
// 纯 dart:io，不依赖 Flutter 运行时；从 fushi/ 向上找仓库根。

import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';

Directory _repoRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    if (File(
      '${dir.path}/.github/workflows/release-desktop.yml',
    ).existsSync()) {
      return dir;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  fail(
    '找不到含 .github/workflows/release-desktop.yml 的仓库根'
    '（从 ${Directory.current.path} 向上）',
  );
}

void main() {
  final root = _repoRoot();
  final workflow = File('${root.path}/.github/workflows/release-desktop.yml');
  late String content;

  setUpAll(() {
    expect(workflow.existsSync(), isTrue, reason: '缺 ${workflow.path}');
    content = workflow.readAsStringSync();
  });

  test('TestFlight 上传门：手动 dispatch 判事件与通道，push 的 debug 每次都传', () {
    // 手动那条门必须同时含事件判断和通道判断；少任何一半普通 debug 重发就会顺手上传。
    expect(
      content.contains(r'[ "$GITHUB_EVENT_NAME" = workflow_dispatch ]'),
      isTrue,
      reason: 'TestFlight 门必须显式要求 workflow_dispatch 事件',
    );
    // push 那条门：必须同时钉住密钥齐全、push 事件、develop 分支、debug 通道，少一项就是
    // 「fork 上红」、「beta/formal 之外的通道也被 push 带着传」或「main 的 push 也传」。
    // 不再按序列限频（2026-11-02），但只认 develop：workflow 的 push 也覆盖 main，main 的
    // commit 数远低于 develop，序列落在 develop 已传号段下面，快进到已传过的 sha 时序列
    // 相同、必撞 App Store Connect 的 409 DUPLICATE。
    expect(
      RegExp(
        r'if \[ "\$CREDS" = true \] && \[ "\$GITHUB_EVENT_NAME" = push \] \\\n\s+&& \[ "\$GITHUB_REF" = refs/heads/develop \] \\\n\s+&& \[ "\$RELEASE_CHANNEL" = debug \]; then\n\s+TESTFLIGHT=true',
      ).hasMatch(content),
      isTrue,
      reason: 'push 门必须是 CREDS && push && refs/heads/develop && debug 四件套',
    );
    // 门禁日志 `debug push, build $RELEASE_SEQUENCE: ...` 是排查「这次 push 传没传、
    // 构建号是几」的入口（apple-signing.md 指向它）；env 映射一丢，日志变成 `build :`。
    // 只在 signing 步骤（step 名到门禁日志之间）里找，别被其它 job 的同名映射蒙过去。
    final int signingStepAt = content.indexOf(
      '- name: Resolve Apple signing mode',
    );
    expect(signingStepAt, greaterThan(-1), reason: '找不到 signing 步骤');
    final int gateLogAt = content.indexOf(
      r'echo "debug push, build $RELEASE_SEQUENCE: TestFlight upload $TESTFLIGHT_NOTE"',
      signingStepAt,
    );
    expect(
      gateLogAt,
      greaterThan(signingStepAt),
      reason: 'push 门必须打印构建号与上传结论，排查入口不能丢',
    );
    expect(
      content
          .substring(signingStepAt, gateLogAt)
          .contains(
            r'RELEASE_SEQUENCE: ${{ steps.channel.outputs.release_sequence }}',
          ),
      isTrue,
      reason: 'signing 步骤必须把共享发布序列喂进 env，门禁日志的构建号要靠它',
    );
    expect(
      content.contains('RELEASE_SEQUENCE % 3'),
      isFalse,
      reason: '「% 3 才传」已撤（2026-11-02 改为每次 debug push 都传），不得回潮',
    );
    expect(
      content.contains(r'[ "$RELEASE_CHANNEL" = beta ]'),
      isTrue,
      reason: 'TestFlight 门必须限定 beta/formal 通道',
    );
    // 上传步骤本身必须挂在门的输出上，不能是 always() 或无条件。签名 IPA 的构建走
    // `signed`（build_only 也签、不传），上传只认 `testflight`。
    expect(
      ciConditionSelection(
        RegExp(
          r'- name: Upload to TestFlight\n\s+if: (.*)\n',
        ).firstMatch(content)?.group(1),
      ),
      "needs.ios.outputs.testflight == 'true'",
      reason: 'TestFlight 上传步骤必须由 ios job 的 testflight 输出把关',
    );
    expect(
      content.contains('testflight: \${{ steps.signing.outputs.testflight }}'),
      isTrue,
      reason: 'ios job 的 testflight 输出必须直接取 signing 步骤的上传门',
    );
    expect(
      content.contains(r'SIGNED="$TESTFLIGHT"'),
      isTrue,
      reason: '要传 TestFlight 就一定要先签：signed 以上传门为底',
    );
    expect(
      RegExp(
        r'- name: Upload to TestFlight\n\s+if: always\(\)',
      ).hasMatch(content),
      isFalse,
      reason: 'TestFlight 上传绝不能是 always()',
    );
  });

  test('debug 通道：手动 dispatch 要 testflight_only，push 走自己那条门', () {
    // 手动 dispatch 一个普通 debug 重发（不带 testflight_only）不得顺手传 TestFlight；
    // push run 被顶掉等情况想补传一份就显式给 testflight_only=true。
    expect(
      content.contains(
        r'elif [ "$RELEASE_CHANNEL" = debug ] && [ "${INPUT_TESTFLIGHT_ONLY:-}" = true ]; then',
      ),
      isTrue,
      reason: 'debug 通道放行 TestFlight 必须以 testflight_only=true 为前提',
    );
    expect(
      content.contains(
        r'INPUT_TESTFLIGHT_ONLY: ${{ github.event.inputs.testflight_only }}',
      ),
      isTrue,
      reason: 'signing 步骤必须把 testflight_only 输入喂进 env，否则门里读到的永远是空',
    );
    // push 事件只能出现在它自己那条门里：手动 dispatch 那条 if 里不得混进
    // push，否则 upload_testflight / build_only 的判断会被 push 绕开。
    final int gateAt = content.indexOf('TESTFLIGHT=false');
    expect(gateAt, greaterThan(-1));
    final int dispatchGateEnd = content.indexOf('TESTFLIGHT=true', gateAt);
    expect(dispatchGateEnd, greaterThan(gateAt));
    expect(
      content.substring(gateAt, dispatchGateEnd).contains('= push'),
      isFalse,
      reason: '手动 dispatch 那条门里不得出现 push 事件',
    );
    // testflight_only 的 run 唯一目的就是上传：门关着（缺密钥等）必须红，不能绿着跳过。
    expect(
      RegExp(
        r'if \[ "\$\{INPUT_TESTFLIGHT_ONLY:-\}" = true \] && \[ "\$TESTFLIGHT" != true \]; then\n\s+echo "::error[^\n]*\n\s+exit 1',
      ).hasMatch(content),
      isTrue,
      reason: 'testflight_only 且上传门关闭时必须 ::error + exit 1',
    );
  });

  test('testflight_only 只做签名 iOS + 传 TestFlight，其余全跳', () {
    final int inputAt = content.indexOf('      testflight_only:');
    expect(inputAt, greaterThan(-1), reason: '缺 testflight_only 输入');
    final String input = content.substring(inputAt, inputAt + 400);
    expect(
      input,
      contains('default: false'),
      reason: 'testflight_only 默认必须 false，否则普通 dispatch 什么都不发',
    );
    expect(input, contains('type: boolean'));

    // 三个不该跑的 job 都要在 job 级 if 里摁掉；漏一个就是 testflight_only 顺手
    // 重发了一次 rolling debug（publish）或白跑一小时 runner（windows / macos）。
    for (final String job in const ['windows', 'macos', 'publish']) {
      // 只允许在 job 体（4 空格缩进）内向下找 if，不能越过下一个 job 头。
      final RegExp jobIf = RegExp(
        '\\n  $job:\\n(?:    .*\\n)*?    if: .*testflight_only != \'true\'',
      );
      expect(
        jobIf.hasMatch(content),
        isTrue,
        reason: 'job「$job」的 if 必须含 testflight_only != \'true\'',
      );
    }
    // ios job 本身必须跑（否则什么都传不了），但未签名 IPA 三步要跳。
    expect(
      RegExp('\\n  ios:\\n    if: .*testflight_only').hasMatch(content),
      isFalse,
      reason: 'ios job 不得被 testflight_only 摁掉',
    );
    for (final String step in const [
      'Build iOS release app (no codesign)',
      'Prepare unsigned iOS IPA release asset',
      'Upload iOS IPA artifact',
    ]) {
      expect(
        RegExp(
          '- name: ${RegExp.escape(step)}\\n\\s+if: .*testflight_only != \'true\'',
        ).hasMatch(content),
        isTrue,
        reason: '步骤「$step」在 testflight_only 下必须跳过',
      );
    }
  });

  test('定时 TestFlight 通道已撤，不得回潮', () {
    // 2026-09-14 ~ 09-16 曾有 testflight-debug.yml 每 8 小时查 App Store Connect 补传
    // debug 包；改由 push 门直接传（现为每次 debug push 都传）后撤掉。两条节律并存会
    // 重复上传。
    expect(
      File('${root.path}/.github/workflows/testflight-debug.yml').existsSync(),
      isFalse,
      reason: '定时通道已撤，debug 上 TestFlight 只走 push 门',
    );
    expect(
      File('${root.path}/tool/asc_latest_build_number.sh').existsSync(),
      isFalse,
      reason: '定时通道的 ASC 判新脚本随通道一起删了',
    );
  });

  test('一次性 Kazumi Ad Hoc 签名通道已删除', () {
    expect(
      File('${root.path}/tool/sign_kazumi_adhoc.sh').existsSync(),
      isFalse,
      reason: '给上游 Kazumi IPA 签名的一次性脚本已随通道删除',
    );
    expect(
      File('${root.path}/tool/asc_api_jwt.rb').existsSync(),
      isFalse,
      reason: 'JWT 生成器只剩 Kazumi 脚本一个消费方，随之删除',
    );
    expect(
      File(
        '${root.path}/.github/workflows/release-desktop.yml',
      ).readAsStringSync().toLowerCase().contains('kazumi'),
      isFalse,
      reason: '桌面发布 workflow 不再带 kazumi 输入与 job',
    );
  });

  test('GitHub Release 的 iOS 资产仍是 no-codesign 包', () {
    expect(
      content.contains('flutter build ios --release --no-codesign'),
      isTrue,
      reason: '未签名 IPA 是侧载用户的唯一入口，不能被签名包顶掉',
    );
    // 上传到 Release 的 artifact 必须来自未签名产物目录，而不是 flutter build ipa
    // 的输出（build/ios/ipa）。
    expect(
      content.contains('path: fushi/build/release-artifacts/fushi-*-ios.ipa'),
      isTrue,
      reason: 'Release 资产必须来自 release-artifacts/（未签名打包路径）',
    );
    // 2026-10-17 起签名 IPA 经 run artifact 交给独立的 `testflight` job（审批门），
    // 所以 `fushi/build/ios/ipa` 会出现在 artifact 上传 / 下载里。守住的不变式不变：
    // 签名 IPA 只能进 `ios-testflight-signed-ipa` 这一个 artifact，它不带
    // publish job 收 Release 资产的 `desktop-artifacts-` 前缀，且 publish 只按平台名逐个收
    // （每个下载门控在它的平台 job 上，ci_step_independence 规则 7）。
    final List<RegExpMatch> signedUploads = RegExp(
      r'\n(\s+)name: ([^\n]+)\n\s+path: fushi/build/ios/ipa/\*\.ipa\n',
    ).allMatches(content).toList();
    expect(signedUploads.map((RegExpMatch m) => m.group(2)).toList(), <String>[
      'ios-testflight-signed-ipa',
    ], reason: '签名 IPA 只能上传成 ios-testflight-signed-ipa 这一个 artifact');
    expect(
      'ios-testflight-signed-ipa'.startsWith('desktop-artifacts-'),
      isFalse,
    );
    expect(
      RegExp(
        r'\n\s+name: (desktop-artifacts-[a-z]+)\n\s+path: fushi/build/release-artifacts\n',
      ).allMatches(content).map((RegExpMatch m) => m.group(1)).toSet(),
      <String>{
        'desktop-artifacts-windows',
        'desktop-artifacts-macos',
        'desktop-artifacts-ios',
        'desktop-artifacts-linux',
      },
      reason: 'publish job 必须只按 desktop-artifacts-<平台> 收 Release 资产',
    );
    expect(
      content,
      isNot(contains('pattern: desktop-artifacts')),
      reason: '不按通配收 Release 资产：每个平台的下载各自门控在它的平台 job 上',
    );
    expect(
      RegExp(r'pattern: ios-testflight|pattern: \*\n').hasMatch(content),
      isFalse,
      reason: '不得有按通配收走签名 IPA 的下载',
    );
    final int publishAt = content.indexOf('\n  publish:\n');
    expect(publishAt, greaterThan(-1));
    expect(
      content.substring(publishAt).contains('ios-testflight-signed-ipa'),
      isFalse,
      reason: 'App Store 签名 IPA 不得作为 Release 资产上传（publish job 不得下载它）',
    );
  });

  test('macOS 签名带强化运行时和安全时间戳', () {
    // 公证的硬性前提。特别是 macos/Runner.xcodeproj 里 fushidicts 的构建脚本用的是
    // `codesign --timestamp=none`，重签这一步就是用来覆盖它的。
    expect(
      content.contains('--force --timestamp --options runtime'),
      isTrue,
      reason: 'Developer ID 重签必须带 --timestamp --options runtime',
    );
    expect(
      'bash ../tool/notarize_submit.sh'.allMatches(content).length,
      2,
      reason: '签了不公证仍会被 Gatekeeper 拦：.app 与 dmg 两次公证都必须走 notarize_submit.sh',
    );
    expect(
      content.contains('xcrun notarytool submit'),
      isFalse,
      reason: 'workflow 里不得再直接调 notarytool submit：它被拒时也退出 0，必须经脚本判 status',
    );
    expect(
      content.contains(
            r'find '
            r'"$MIHON_PREFIX"'
            r" -type f -name '*.jar' -print0",
          ) &&
          content.contains(r'unzip -Z1 "$jar_abs"') &&
          content.contains(r'zip -q "$jar_abs" "${signed_entries[@]}"'),
      isTrue,
      reason:
          '公证会解开 jar 检查里面的 Mach-O：mihon_bridge 下 jar 内的原生库必须先'
          '用 Developer ID 签名并写回 jar（2026-10-10 公证 12 条拒绝全在 m-extension-server.jar 内）',
    );
    final notarize = File('${root.path}/tool/notarize_submit.sh');
    expect(notarize.existsSync(), isTrue, reason: '缺 ${notarize.path}');
    final script = notarize.readAsStringSync();
    expect(
      script.contains('xcrun notarytool submit') &&
          script.contains('--output-format json') &&
          script.contains('"\$status" != "Accepted"') &&
          script.contains('xcrun notarytool log'),
      isTrue,
      reason:
          '公证成败必须以 JSON status == Accepted 为准，被拒时打印 notarytool log'
          '（2026-10-10：被拒 status: Invalid 时 notarytool 退出 0，失败被推迟到 stapler）',
    );
    expect(
      content.contains('xcrun stapler staple'),
      isTrue,
      reason: '不装订票据的话用户离线首启会被拦',
    );
  });

  test('导入证书后必须放开钥匙串分区列表', () {
    // 少了这步，无人值守 runner 上 codesign 会等一个永远不来的 UI 授权。
    // iOS 和 macOS 两个 job 各要一次。
    final occurrences = 'security set-key-partition-list'
        .allMatches(content)
        .length;
    expect(
      occurrences,
      greaterThanOrEqualTo(2),
      reason:
          'iOS 与 macOS 两条导入路径都必须调用 set-key-partition-list，'
          '实际出现 $occurrences 次',
    );
  });

  test('Apple 凭据缺失时不得让发布链路失败', () {
    // 每个签名步骤的 if 都要有一个顶层 && 合取项读「签名模式」探测的输出：没配凭据时
    // 探测出 false，签名链整段跳过，fork 和无账号状态下的发布不会红。只看 if 不为空
    // 不够（`!cancelled() && steps.x.outcome == 'success'` 也不为空），按解析出的步骤读
    // 它的合取项（id / env 等键在 if 前后的顺序不限）。
    final CiWorkflow workflow = parseCiWorkflow('release-desktop.yml', content);
    const String iosSigned = "steps.signing.outputs.signed == 'true'";
    const String macosSigned = "steps.signing.outputs.macos_signed == 'true'";
    const Map<String, String> gate = <String, String>{
      'Import iOS distribution certificate': iosSigned,
      'Install provisioning profile and signing xcconfig': iosSigned,
      'Build signed iOS App Store IPA': iosSigned,
      'Upload to TestFlight': "needs.ios.outputs.testflight == 'true'",
      'Import Developer ID certificate': macosSigned,
      'Sign macOS app with Developer ID': macosSigned,
      'Notarize and staple macOS app': macosSigned,
      'Sign and notarize macOS dmg': macosSigned,
    };
    for (final MapEntry<String, String> e in gate.entries) {
      final List<CiStep> named = <CiStep>[
        for (final CiJob job in workflow.jobs)
          for (final CiStep s in job.steps)
            if (s.name == e.key) s,
      ];
      expect(named, isNotEmpty, reason: 'release-desktop.yml 里找不到步骤「${e.key}」');
      for (final CiStep s in named) {
        expect(
          s.condition == null
              ? const <String>[]
              : ciConditionConjuncts(s.condition!),
          contains(e.value),
          reason: '步骤「${e.key}」的 if 必须有顶层合取项 ${e.value}（签名模式探测的输出）',
        );
      }
    }
    // TestFlight 的门是 ios job 的输出，它必须就是签名模式探测的结果。
    final CiJob ios = workflow.jobs.singleWhere((CiJob j) => j.id == 'ios');
    expect(
      ios.outputs['testflight'],
      r'${{ steps.signing.outputs.testflight }}',
      reason: 'ios job 的 testflight 输出必须取签名模式探测（steps.signing）',
    );
  });

  test('ITSAppUsesNonExemptEncryption 已声明，TestFlight 不卡出口合规', () {
    final plist = File(
      '${root.path}/fushi/ios/Runner/Info.plist',
    ).readAsStringSync();
    expect(
      plist.contains('ITSAppUsesNonExemptEncryption'),
      isTrue,
      reason:
          '不声明的话每个 TestFlight 构建都要网页上手动答出口合规问卷，'
          'CI 自动发布失去意义',
    );
  });
}
