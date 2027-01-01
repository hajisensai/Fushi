import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

/// 同一个平台的 PR 和发布只允许调用同一份构建实现。发布审批仍在入口。
void main() {
  for (final String platform in [
    'windows',
    'macos',
    'ios',
    'linux',
    'android',
  ]) {
    final String job = platform == 'android' ? 'build' : platform;
    final String release = platform == 'android'
        ? 'release.yml'
        : 'release-desktop.yml';
    final String pr = platform == 'android'
        ? 'main.yml'
        : 'build-multiplatform.yml';
    final String target = '_build-$platform.yml';

    test('$target 只接受 workflow_call，构建不带发布审批或并发锁', () {
      final YamlMap workflow = workflowYaml(target);
      expect((workflow['on'] as YamlMap).keys, ['workflow_call']);
      final YamlMap mode =
          workflow['on']['workflow_call']['inputs']['mode'] as YamlMap;
      expect(mode['required'], isTrue);
      expect(mode['type'], 'string');
      expect(workflow.containsKey('concurrency'), isFalse);
      expect((workflow['jobs'] as YamlMap).keys, [job]);
      final YamlMap build = workflow['jobs'][job] as YamlMap;
      expect(build.containsKey('environment'), isFalse);
      expect(build.containsKey('concurrency'), isFalse);
      expect(build['timeout-minutes'], isNotNull);
      expect(build['runs-on'], isNotEmpty);
      final YamlMap checkout = (build['steps'] as YamlList).first as YamlMap;
      expect(checkout['uses'], startsWith('actions/checkout@'));
      expect(checkout['with']['fetch-depth'], 0);
    });

    for (final (String file, String mode) in [
      if (platform != 'linux') (pr, 'pr'),
      (release, 'release'),
    ]) {
      test('$file/$job 传递 $mode 的权限和输入', () {
        final YamlMap call = workflowYaml(file)['jobs'][job] as YamlMap;
        expect(call['uses'], './.github/workflows/$target');
        expect(call['with']['mode'], mode);
        expect(call.containsKey('steps'), isFalse);
        expect(call.containsKey('environment'), isFalse);
        final List<YamlMap> steps = workflowDirectSteps(file, job);
        final Iterable<YamlMap> channel = steps.where(
          (YamlMap s) => s['id'] == 'channel',
        );
        if (mode == 'pr') {
          expect(call.containsKey('secrets'), isFalse);
          expect((call['permissions'] as YamlMap).values, everyElement('read'));
          expect(channel, isEmpty);
        } else {
          // secret 只声明不传也能通过语法校验，会在运行时变成空值。
          final YamlMap contract =
              workflowYaml(target)['on']['workflow_call']['secrets'] as YamlMap;
          final YamlMap forwarded = call['secrets'] as YamlMap;
          expect(forwarded.keys, unorderedEquals(contract.keys));
          expect(forwarded, isNotEmpty);
          for (final String key in contract.keys.cast<String>()) {
            expect(
              forwarded[key],
              '\${{ secrets.$key }}',
              reason: '$file/$job/$key',
            );
          }
          expect(channel, hasLength(1));
          if (platform != 'android') {
            expect(
              channel.single['uses'],
              './.github/actions/resolve-desktop-channel',
            );
          }
        }
        if (platform == 'android') {
          final YamlMap native = steps.singleWhere(
            (YamlMap s) => s['uses'] == './.github/actions/android-native-libs',
          );
          expect(
            native['with']['abis'],
            mode == 'release'
                ? r'${{ steps.channel.outputs.abis }}'
                : 'arm64-v8a',
          );
          if (mode == 'release') {
            // 调试包只有 arm64；正式 / 测试版三个 ABI；候选包是调试包没有的那两个。
            expect(
              channel.single['run'],
              allOf(
                contains("ABIS='arm64-v8a armeabi-v7a x86_64'"),
                contains(
                  r'if [ "$BUILD_DEBUG_CHANNEL_APK" = true ]; then ABIS=arm64-v8a; fi',
                ),
                contains("ABIS='armeabi-v7a x86_64'"),
                contains("PLATFORMS='android-arm android-arm64 android-x64'"),
                contains("PLATFORMS='android-arm android-x64'"),
              ),
            );
            final YamlMap debug = steps.singleWhere(
              (YamlMap s) => s['id'] == 'debug_channel_apk',
            );
            expect(debug['run'], contains('--target-platform android-arm64'));
            final YamlMap split = steps.singleWhere(
              (YamlMap s) => s['id'] == 'split_release_apk',
            );
            expect(split['run'], contains('--split-per-abi'));
            for (final YamlMap step in steps.where(
              (YamlMap s) =>
                  s['with']?['name'] ==
                  r'${{ steps.native_store.outputs.p2p }}',
            )) {
              expect(
                step['if'],
                contains(
                  "steps.channel.outputs.build_debug_channel_apk != 'true'",
                ),
              );
            }
          }
        }
        if (platform == 'windows' || platform == 'macos') {
          final Iterable<Object?> actions = steps.map((YamlMap s) => s['uses']);
          expect(
            actions,
            containsAll([
              './.github/actions/setup-fushi-native',
              './.github/actions/build-libtorrent-$platform',
              './.github/actions/build-mihon-$platform',
              if (platform == 'windows')
                './.github/actions/build-galgame-helper',
            ]),
          );
        }
      });
    }
  }
}
