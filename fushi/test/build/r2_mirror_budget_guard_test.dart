import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('R2 镜像先清理、再按 8GB 安全线上传，失败时回滚半成品', () {
    final String workflow = File(
      '../.github/workflows/mirror-releases.yml',
    ).readAsStringSync();

    expect(workflow, contains("MAX_BUCKET_BYTES: '8000000000'"));
    // 第三方 action 一律钉 40 位 SHA（全仓守卫 workflow_action_sha_pin_guard_test），
    // 具体 SHA 由 Dependabot 升级，这里只确认镜像 job 仍走钉死的 checkout。
    expect(workflow, matches(RegExp(r'actions/checkout@[0-9a-f]{40} # v')));
    expect(workflow, contains('node --test tool/r2_mirror_plan.test.mjs'));
    // 上传 / 写台账带显式 success()（ci_step_independence 规则 3：前面任何检查红了都
    // 不入库），选择条件仍是容量判定。
    expect(
      workflow,
      contains(
        "if: \${{ success() && steps.capacity.outputs.allowed == 'true' }}",
      ),
    );
    expect(workflow, contains('Roll back partial upload on failure'));
    expect(workflow, contains('mirrored-rollback.json'));
    expect(workflow, contains('未知存量当 0'));
    // 空台账字面量只许出现在人工触发的引导步骤里，且必须先确认桶里没有台账
    // 才写。守卫按步骤切片，而不是全文禁止：全文禁止分不清「读失败时假装桶为空」
    // （必须 fail closed）和「显式引导一个空桶」（有存在性检查、拒绝覆盖）。
    const String emptyLedger = "echo '{\"schemaVersion\":2,\"releases\":[]}'";
    final String bootstrap = _step(
      workflow,
      'Bootstrap verified-empty R2 ledger',
    );
    final String readLedger = _step(workflow, 'Read current R2 ledger');
    expect(
      bootstrap,
      contains("github.event.inputs.bootstrap_empty_ledger == 'true'"),
      reason: '引导空台账只能由人工 dispatch 显式触发',
    );
    expect(
      bootstrap.indexOf('容量台账已经存在，拒绝覆盖'),
      allOf(greaterThan(-1), lessThan(bootstrap.indexOf(emptyLedger))),
      reason: '引导必须先查存在、拒绝覆盖，再写空台账',
    );
    expect(bootstrap, contains('本次不会上传任何 Release 资产'));
    expect(
      readLedger,
      isNot(contains('schemaVersion":2,"releases":[]')),
      reason: '台账读取失败必须 fail closed，不能假装桶为空',
    );
    expect(readLedger, contains('exit 1'));
    expect(
      emptyLedger.allMatches(workflow).length,
      1,
      reason: '空台账字面量只许在引导步骤出现一次，别的步骤不得自造空台账',
    );

    final int prune = workflow.indexOf('Prune old releases before uploading');
    final int upload = workflow.indexOf('Upload assets and commit ledger');
    expect(prune, greaterThan(0));
    expect(
      upload,
      greaterThan(prune),
      reason: '必须先释放旧版本容量，再开始上传，不能用上传后的 prune 制造日峰值',
    );

    expect(
      workflow,
      isNot(contains('Cache Reserve')),
      reason: '零付费方案只允许 R2 免费层，不启用付费 Cache Reserve',
    );
  });

  test('镜像只在发布清单确认资产就位后动手，且镜不全就红', () {
    // v2.2.4：release published 13:14 触发镜像，Android 包 13:44、桌面包 14:52 才上传，
    // 于是只镜像到 3 个 bridge apk 却报 success —— fushi.moe 的「Cloudflare 镜像」
    // 三天都在 302 去 GitHub。这条守卫钉住修复后的两个不变式：就位再动手、镜不全就红。
    final String workflow = File(
      '../.github/workflows/mirror-releases.yml',
    ).readAsStringSync();

    // 唤醒通道：一个指向 update-manifest 分支的 push 触发器一度写在 workflow 里，
    // 实测是**死代码**——两条独立原因任一成立就够：GitHub 对 push 事件是从被推送的
    // 那个 ref 读 `.github/workflows/` 决定跑什么，而 update-manifest 是只放 6 个
    // JSON 的孤儿分支（上面没有 workflow 文件）；而且清单是 GITHUB_TOKEN 推的，
    // 它的 push 不级联新 run。实测 `actions/runs?branch=update-manifest` 的
    // total_count 至今为 0。所以这条触发器必须不在，唤醒只能走显式 dispatch。
    expect(
      workflow,
      isNot(contains('branches: [update-manifest]')),
      reason:
          '这条 push 触发器是死的（孤儿分支上没有 workflow 文件 + '
          'GITHUB_TOKEN 的 push 不级联），留着只会让人以为镜像会自己醒过来',
    );
    expect(
      workflow,
      contains('assert_complete:'),
      reason:
          '自动唤醒必须能声明「按清单校验完整性」，否则它和人工补救一样绕过就位门，'
          '下游那条完整性断言就永远拿不到输入',
    );
    expect(
      File('../tool/publish_update_manifest.sh').readAsStringSync(),
      contains('gh workflow run mirror-releases.yml'),
      reason:
          '清单落地才是「这批资产已上传完」的信号，唤醒必须挂在那一刻；'
          'workflow_dispatch 是 GITHUB_TOKEN 无级联规则的明文例外',
    );
    expect(
      _step(workflow, 'Checkout'),
      isNot(contains(r'ref: ${{ github.event.repository.default_branch }}')),
      reason:
          '钉默认分支会让 release 路径签出 main 的 tip 而不是被打 tag 的那个 '
          'commit；develop 领先 main 273 个提交时，手动 dispatch 还会因为 main 上'
          '没有判据脚本直接 ENOENT 打红',
    );

    final String target = _step(workflow, 'Resolve target release');
    expect(target, contains('latest-stable-fushi.json?ref=update-manifest'));
    expect(
      target,
      contains('node tool/r2_mirror_readiness.mjs'),
      reason: '就位判据必须走带单测的脚本，不要再内联进 workflow',
    );
    expect(
      target,
      contains('node --test tool/r2_mirror_readiness.test.mjs'),
      reason: '判据脚本的单测要在用它之前跑，和 r2_mirror_plan 同规格',
    );
    expect(
      File('../tool/r2_mirror_readiness.mjs').existsSync(),
      isTrue,
      reason: 'workflow 引用的判据脚本必须真的在仓库里',
    );
    // 「不就位就 exit 0」不能是永久状态：镜像三天只镜到 bridge 包却报 success，
    // 正是这么躺过来的。published 很久了仍未就位 = 发布链路没写完清单、或唤醒断了，
    // 两者都必须响。
    expect(
      target,
      contains('Mirror readiness stalled'),
      reason: '就位门必须有陈旧兜底，否则「本次不镜像」可以静默绿到天荒地老',
    );

    final String build = _step(workflow, 'Build bounded mirror manifest');
    expect(
      build,
      contains('expected-assets.txt'),
      reason: '镜像集合要拿发布清单登记的名单核对，而不是「有几个算几个」',
    );
    expect(
      build,
      contains('发布清单登记的资产没进镜像集合'),
      reason: '缺资产必须让 job 红，不能再产出一次「成功但没用」的镜像',
    );
    expect(
      build,
      contains('oversize-assets.txt'),
      reason: '超单文件上限的资产要落盘并进 summary，别隐身在日志里',
    );
  });

  test('官网的更新清单：包镜像成功之后才换，两条 workflow 对上限一致', () {
    String yaml(String name) =>
        File('../.github/workflows/$name').readAsStringSync();
    final String mirror = yaml('mirror-releases.yml');
    final String official = yaml('publish-official-manifest.yml');
    final String publisher = File(
      '../tool/publish_official_manifest.mjs',
    ).readAsStringSync();

    final String job = _jobs(mirror)['official-manifest']!;
    expect(job, contains('\n    needs: mirror\n'));
    expect(job, contains("needs.mirror.outputs.upload == 'success'"));
    expect(job, contains('gh workflow run publish-official-manifest.yml'));
    expect(job, contains('actions: write'));
    expect(job, contains('-f channel=stable'));
    expect(mirror, contains(r'upload: ${{ steps.upload.outcome }}'));
    expect(
      _step(mirror, 'Upload assets and commit ledger'),
      contains('id: upload'),
    );

    // 清单只有一个写入者，按通道串行、读分支最新提交，并发发布才不会旧盖新。
    expect(
      official,
      contains(r'group: official-update-manifest-${{ inputs.channel }}'),
    );
    expect(official, contains('cancel-in-progress: false'));
    expect(official, contains('origin update-manifest'));
    expect(
      mirror,
      isNot(contains('releases/update-manifest/')),
      reason: '清单只由 publish_official_manifest.mjs 写',
    );

    String limit(String text) =>
        RegExp(r"MAX_ASSET_MB: '(\d+)'").firstMatch(text)!.group(1)!;
    expect(limit(official), limit(mirror));
    expect(
      RegExp(r'BUCKET: (\S+)').firstMatch(official)!.group(1),
      RegExp(r'BUCKET: (\S+)').firstMatch(mirror)!.group(1),
    );

    // 发布端写的 R2 键就是客户端请求的那个：Worker 把 /releases/v/<tag>/<name> 映射到
    // releases/<tag>/<name>。
    expect(publisher, contains("KEY_PREFIX = 'releases/update-manifest/'"));
    expect(
      File('lib/src/utils/misc/update_checker_net.dart').readAsStringSync(),
      contains("kOfficialManifestTag = 'update-manifest'"),
    );
  });

  test('调用 publish_update_manifest.sh 的发布 job 必须有 actions: write', () {
    // 唤醒镜像走 `gh workflow run`，GitHub 要 token 带 actions: write。发布 job 都是
    // job 级显式 `permissions:`，没列出的 scope 一律置 none——只写 contents: write
    // 的话 dispatch 必 403，而脚本对 dispatch 失败只打 ::error 不阻塞发布，
    // 净效果就是「全程绿灯、永不镜像」，和 BUG-2168 的翻车形态同形。
    const List<String> workflows = <String>[
      '../.github/workflows/release.yml',
      '../.github/workflows/release-desktop.yml',
    ];
    int callers = 0;
    for (final String path in workflows) {
      for (final MapEntry<String, String> job in _jobs(
        File(path).readAsStringSync(),
      ).entries) {
        if (!job.value.contains('tool/publish_update_manifest.sh')) continue;
        callers++;
        final String permissions = _permissions(job.value);
        expect(
          permissions,
          isNotEmpty,
          reason: '$path job ${job.key} 调用发布脚本，必须显式声明 permissions',
        );
        // 按「键: 值」整行匹配，注释里提到 actions: write 不算数。
        expect(
          RegExp(
            r'^\s+actions:\s*write\s*$',
            multiLine: true,
          ).hasMatch(permissions),
          isTrue,
          reason:
              '$path job ${job.key} 要 gh workflow run 唤醒镜像，'
              '缺 actions: write 则 dispatch 403',
        );
      }
    }
    expect(
      callers,
      greaterThan(0),
      reason:
          '两条发布 workflow 里至少要有一个 job 调用 publish_update_manifest.sh，'
          '否则这条守卫在真空里恒真',
    );
  });
}

/// 把 workflow 的 `jobs:` 段按 job 名切成 {job 名: job 正文}。
Map<String, String> _jobs(String workflow) {
  const String marker = '\njobs:\n';
  final int jobsStart = workflow.indexOf(marker);
  expect(jobsStart, greaterThan(-1), reason: 'workflow 里必须有 jobs: 段');
  final String body = workflow.substring(jobsStart + marker.length);
  final RegExp header = RegExp(r'^  ([A-Za-z0-9_-]+):\s*$', multiLine: true);
  final List<RegExpMatch> heads = header.allMatches(body).toList();
  expect(heads, isNotEmpty, reason: 'jobs: 段里至少要有一个 job');
  return <String, String>{
    for (int i = 0; i < heads.length; i++)
      heads[i].group(1)!: body.substring(
        heads[i].end,
        i + 1 < heads.length ? heads[i + 1].start : body.length,
      ),
  };
}

/// 切出一个 job 正文里 job 级 `permissions:` 块（到下一个同级键为止）；没有则空串。
String _permissions(String job) {
  const String marker = '\n    permissions:\n';
  final int start = job.indexOf(marker);
  if (start == -1) return '';
  final int bodyStart = start + marker.length;
  final RegExpMatch? next = RegExp(
    r'^    [A-Za-z0-9_-]+:',
    multiLine: true,
  ).firstMatch(job.substring(bodyStart));
  return job.substring(
    bodyStart,
    next == null ? job.length : bodyStart + next.start,
  );
}

/// 切出 workflow 里名为 [name] 的一个 step（从它的 `- name:` 到下一个 `- name:`）。
/// 步骤不存在时直接失败，免得后面的负向断言对空串真空通过。
String _step(String workflow, String name) {
  final int start = workflow.indexOf('- name: $name');
  expect(start, greaterThan(-1), reason: 'workflow 里必须有步骤「$name」');
  final int next = workflow.indexOf('\n      - name: ', start + 1);
  return workflow.substring(start, next == -1 ? workflow.length : next);
}
