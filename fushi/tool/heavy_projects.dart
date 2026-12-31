// Project choices for Codex and Claude. The agent shows the question,
// then calls the CLI only after the user chooses a named project.
//   node <checkout>/tool/claude_hooks/heavy_exec.mjs --projects list
//   node <checkout>/tool/claude_hooks/heavy_exec.mjs --projects allow <code>
import 'dart:convert';
import 'dart:io';

import 'test_flow/heavy_job.dart' show heavyStateDir;
import 'test_flow/heavy_offload.dart' show heavyOffloadConfig;
import 'test_flow/heavy_project_consent.dart';
import 'test_flow/heavy_project_review.dart';

String? _workers() => heavyOffloadConfig(
  Platform.environment,
  File.fromUri(Platform.script).parent.parent.path,
);

Future<void> main(List<String> args) async {
  final HeavyProjectStore store = HeavyProjectStore(heavyStateDir());
  try {
    if (args.length == 1 && args.first == 'notice') {
      final Object? data = jsonDecode(
        await stdin.transform(utf8.decoder).join(),
      );
      if (data is! List || data.length > 12) {
        throw const FormatException('invalid input');
      }
      final List<Object?> answers = <Object?>[];
      final List<int> local = <int>[];
      for (int i = 0; i < data.length; i++) {
        final Object? row = data[i];
        if (row is! Map || row['cwd'] is! String || row['words'] is! List) {
          continue;
        }
        final String cwd = row['cwd'] as String;
        if (!Directory(cwd).isAbsolute) continue;
        final List<Object?> words = (row['words'] as List).cast<Object?>();
        if (words.isEmpty || words.any((Object? w) => w is! String)) continue;
        final HeavyProjectReview review = heavyReviewProject(
          words.cast<String>(),
          cwd: cwd,
          environment: Platform.environment,
          stateDir: heavyStateDir(),
          workersConfig: _workers(),
          mayAsk: true,
        );
        if (review.approved == null) local.add(i);
        if (review.notice case final HeavyProjectRecord r) {
          answers.add(<String, String>{
            'code': r.code,
            'question': heavyProjectNotice(r),
          });
        }
      }
      stdout.write(
        jsonEncode(<String, Object?>{'notices': answers, 'local': local}),
      );
      return;
    }
    if (args.isEmpty || (args.length == 1 && args.first == 'list')) {
      final List<HeavyProjectRecord> rows = store.list();
      if (rows.isEmpty) stdout.writeln('暂无项目上云选择。未登记项目默认只在本机运行。');
      String? destination;
      if (rows.any((HeavyProjectRecord r) => r.allowed)) {
        try {
          destination = HeavyProjectCloud.read(_workers())?.key;
        } on FormatException {
          // Keep local decisions visible and revocable even with a broken configuration.
        } on FileSystemException {
          // A missing or unreadable config cannot grant current permission.
        }
      }
      for (final HeavyProjectRecord r in rows) {
        final String status = r.allowed && r.destination != destination
            ? '暂停上云（信箱变更或配置不可用）'
            : r.status;
        stdout.writeln(
          '${r.code}  「${r.name}」  $status  ${r.task}  ${r.providers}',
        );
      }
      return;
    }
    const Map<String, HeavyProjectChoice> commands =
        <String, HeavyProjectChoice>{
          'allow': HeavyProjectChoice.allow,
          'local': HeavyProjectChoice.local,
          'later': HeavyProjectChoice.later,
          'reset': HeavyProjectChoice.pending,
        };
    if (args.length != 2 || !commands.containsKey(args.first)) {
      throw const FormatException('usage');
    }
    final HeavyProjectChoice choice = commands[args.first]!;
    final String code = args.last.toLowerCase();
    if (choice == HeavyProjectChoice.allow) {
      final HeavyProjectCloud? cloud = HeavyProjectCloud.read(_workers());
      if (cloud == null ||
          !store.list().any(
            (HeavyProjectRecord r) =>
                r.code == code && r.destination == cloud.key,
          )) {
        stderr.writeln('项目不存在或信箱已变更，未授权。请等下一次任务重新确认。');
        exitCode = 64;
        return;
      }
    }
    final HeavyProjectRecord r = store.decide(code, choice);
    stdout.writeln(
      '项目「${r.name}」(${r.code}) 已设为“${r.status}”。'
      '${choice == HeavyProjectChoice.later ? '7 天后遇到合适的任务再问。' : ''}'
      '没有启动或重跑任何任务。',
    );
  } on FormatException {
    stderr.writeln(
      '未修改。用 --projects list 查看项目，再用 --projects allow|local|later|reset <项目编号>。',
    );
    exitCode = 64;
  } on FileSystemException {
    stderr.writeln('无法保存本机选择，请核对本机调度器状态目录权限。');
    exitCode = 74;
  }
}
