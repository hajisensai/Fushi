import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';
import '../helpers/workflow_yaml.dart';

/// `build_only` 出包不发布开关的不变式。
///
/// 用途：正式版要先出候选包给人装了测，测过再发。没有这个开关时，
/// `workflow_dispatch` 恒 `PUBLISH_MANAGED_RELEASE=true`——想出正式版包就必然
/// 同时发出正式 Release，无法把「构建」和「发布」这两个决定分开。
///
/// 这条守卫钉四件事，每一件失守都会让开关变成**看起来在用、实际没挡住**：
///
/// 1. 两条 workflow 都声明了这个输入，且默认 false（默认发布，保持既有行为）。
/// 2. Android、桌面四平台及 publish 的 channel 步骤都关闭发布和更新清单。
/// 3. 签名门与 TestFlight 上传门分离，只有后者被 build_only 挡住。
/// 4. APK 仍作为 run artifact 留给测试人员。
const String _android = 'release.yml';
const String _desktop = 'release-desktop.yml';

YamlMap _signing() => workflowSteps(
  _desktop,
  'ios',
).singleWhere((YamlMap step) => step['id'] == 'signing');

void main() {
  test('两条发布 workflow 都声明 build_only，且默认 false', () {
    for (final String file in <String>[_android, _desktop]) {
      final YamlMap input =
          workflowYaml(file)['on']['workflow_dispatch']['inputs']['build_only']
              as YamlMap;
      expect(input['type'], 'boolean', reason: file);
      expect(input['default'], isFalse, reason: file);
    }
  });

  test('build_only 在所有构建和发布通道关闭发布与更新清单', () {
    final YamlMap outputs =
        actionYaml('./.github/actions/resolve-desktop-channel')['outputs']
            as YamlMap;
    for (final String key in <String>[
      'publish_managed_release',
      'publish_manifest',
      'body',
      'rolling_debug',
      'tag',
      'publish_tag',
    ]) {
      expect(outputs[key]['value'], '\${{ steps.channel.outputs.$key }}');
    }
    for (final String job in <String>[
      'build',
      'windows',
      'macos',
      'linux',
      'ios',
      'publish',
    ]) {
      final String file = job == 'build' ? _android : _desktop;
      final YamlMap channel = workflowDirectSteps(
        file,
        job,
      ).singleWhere((YamlMap step) => step['id'] == 'channel');
      if (file == _desktop) {
        expect(
          channel['uses'],
          './.github/actions/resolve-desktop-channel',
          reason: job,
        );
      }
      // 展开 composite 后既包含调用点也包含内部步骤，只在真的执行脚本的节点上验 env。
      final YamlMap resolver = workflowSteps(file, job).singleWhere(
        (YamlMap step) => step['id'] == 'channel' && step.containsKey('run'),
      );
      expect(
        resolver['env']['INPUT_BUILD_ONLY'],
        r'${{ github.event.inputs.build_only }}',
        reason: job,
      );
      final String script = resolver['run'] as String;
      const String marker = r'if [ "$INPUT_BUILD_ONLY" = "true" ]; then';
      int at = script.indexOf(marker);
      int seen = 0;
      while (at >= 0) {
        seen += 1;
        // 块尾就是这段 if 的 `fi`：从 marker 起找第一个行首只有空白 + fi 的行。
        final int end = script.indexOf(RegExp(r'\n\s*fi\n'), at);
        expect(
          end,
          greaterThan(at),
          reason: '$job 第 $seen 个 build_only 分支没有闭合的 fi',
        );
        final String block = script
            .substring(at)
            .split(RegExp(r'\n\s*fi\n'))
            .first;

        expect(
          block,
          contains('PUBLISH_MANAGED_RELEASE=false'),
          reason:
              '$job 第 $seen 个 build_only 分支没摁 '
              'PUBLISH_MANAGED_RELEASE（该 job 会照常建/改 Release）',
        );
        expect(
          block,
          contains('PUBLISH_MANIFEST=false'),
          reason:
              '$job 第 $seen 个 build_only 分支没摁 PUBLISH_MANIFEST'
              '——只摁 Release 不摁清单，更新清单会指向一个不存在的 release，'
              '客户端更新器直接踩空',
        );

        at = script.indexOf(marker, end);
      }
      expect(seen, greaterThan(0), reason: '$job 没有任何 build_only 分支');
    }
  });

  test('build_only 时不上传 TestFlight（不可回收的外发）', () {
    final YamlMap signing = _signing();
    expect(
      signing['env']['INPUT_BUILD_ONLY'],
      r'${{ github.event.inputs.build_only }}',
    );
    final String signingRun = signing['run'] as String;
    final int at = signingRun.indexOf('TESTFLIGHT=false');
    expect(at, greaterThan(-1), reason: '找不到 TestFlight 判定块');

    final String block = signingRun
        .substring(at)
        .split(RegExp(r'^\s*fi\s*$', multiLine: true))
        .first;
    expect(block, contains('TESTFLIGHT=true'));
    expect(
      block,
      contains(r'[ "${INPUT_BUILD_ONLY:-}" != true ]'),
      reason:
          'TestFlight 上传必须被 build_only 挡住：同一个版本号下构建号必须'
          '单调，传上去不可回收，而 build_only 的语义是「还没决定要不要发」',
    );
  });

  test('build_only 签 iOS 包但不传：签名门与上传门分开', () {
    // build_only 是发版前的演练：签名链路（描述文件、小组件扩展的手动签名、ExportOptions）
    // 必须在这里跑到，否则它坏了要到真发版才红（2026-11 FushiWidgets 签名冲突就是这样漏的）。
    final String signingRun = _signing()['run'] as String;
    final int at = signingRun.indexOf(r'SIGNED="$TESTFLIGHT"');
    expect(at, greaterThan(-1), reason: 'signing 步骤没有单独的签名门');
    final String block = signingRun
        .substring(at)
        .split(RegExp(r'^\s*fi\s*$', multiLine: true))
        .first;
    expect(block, contains('SIGNED=true'));
    expect(block, contains(r'[ "$CREDS" = true ]'));
    expect(block, contains(r'[ "$GITHUB_EVENT_NAME" = workflow_dispatch ]'));
    expect(block, contains(r'[ "${INPUT_BUILD_ONLY:-}" = true ]'));
    expect(signingRun, contains(r'echo "signed=$SIGNED" >> "$GITHUB_OUTPUT"'));

    for (final String step in const <String>[
      'Import iOS distribution certificate',
      'Install provisioning profile and signing xcconfig',
      'Build signed iOS App Store IPA',
      'Upload signed TestFlight IPA artifact',
    ]) {
      // 只认 if 的「选择」部分：步骤各自点名的前序依赖（!cancelled() /
      // steps.<id>.outcome）不算签名门。
      final YamlMap node = workflowSteps(_desktop, 'ios').namedStep(step);
      expect(
        ciConditionConjuncts(node['if'] as String),
        contains("steps.signing.outputs.signed == 'true'"),
        reason: '「$step」必须挂签名门（signed），build_only 才会真跑签名链路',
      );
    }
    // 上传 TestFlight 的 job 只认上传门；挂成 signed 就是 build_only 顺手外发。
    final YamlMap ios = workflowJob(_desktop, 'ios');
    expect(
      ios['outputs']['testflight'],
      r'${{ steps.signing.outputs.testflight }}',
    );
    final String callee =
        (workflowYaml(_desktop)['jobs']['ios']['uses'] as String)
            .split('/')
            .last;
    expect(
      workflowYaml(
        callee,
      )['on']['workflow_call']['outputs']['testflight']['value'],
      r'${{ jobs.ios.outputs.testflight }}',
    );
    final YamlMap upload = workflowJob(_desktop, 'testflight');
    expect(
      ciConditionConjuncts(upload['if'] as String),
      contains("needs.ios.outputs.testflight == 'true'"),
    );
    expect(upload.span.text, isNot(contains('outputs.signed')));
  });

  test('build_only 不影响两条上传本体资产的路径本身存在', () {
    // 2026-09-08：正式版桥包硬门已按用户决定移除（老 Hibiki v1.2.0 用户已迁完），
    // 所以这里不再断言那道门。改为守住一件仍然要紧的事：build_only 只该摁掉
    // **发布**，不该顺手把上传步骤删了——否则 run 页面上连产物都拿不到，
    // 「出包给人测」这个用途本身就没了。
    final YamlMap artifact = workflowSteps(_android, 'build').singleWhere(
      (YamlMap s) => s['name'] == 'Upload APK artifacts to workflow run',
    );
    expect(artifact['uses'], startsWith('actions/upload-artifact@'));
    // 必须在构建全部成功后上传。除发布模式和候选包（另有自己的上传步骤）外，不能再选通道或按
    // build_only 过滤。
    expect(
      ciConditionConjuncts(artifact['if'] as String),
      unorderedEquals(<String>[
        'success()',
        "inputs.mode == 'release'",
        "inputs.part != 'candidates'",
      ]),
    );
    final List<String> publish = workflowSteps(
      _android,
      'publish-android',
    ).map((YamlMap s) => s['name']).whereType<String>().toList();
    for (final String upload in <String>[
      'Upload APKs to GitHub Release event',
      'Publish Android channel release',
    ]) {
      expect(
        publish,
        contains(upload),
        reason: '上传路径「$upload」不见了；build_only 只改开关，不该动上传步骤',
      );
    }
  });
}
