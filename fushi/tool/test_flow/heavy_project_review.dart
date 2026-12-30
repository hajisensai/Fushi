// Discovery is read-only with respect to the checkout. It may record a
// pending question, never an approval. Both the hook and the actual runner
// use this decision, with the latter operating on the shell's real argv.
import 'dart:io';

import 'heavy_commands.dart';
import 'heavy_guest.dart';
import 'heavy_project_consent.dart';
import 'heavy_project_tools.dart' show heavyProjectToolCommand;

typedef HeavyProjectReview = ({
  HeavyGuestTarget? approved,
  HeavyProjectRecord? notice,
});

const HeavyProjectReview _local = (approved: null, notice: null);

HeavyProjectReview heavyReviewProject(
  List<String> command, {
  required String cwd,
  required Map<String, String> environment,
  required Directory stateDir,
  required String? workersConfig,
  required bool mayAsk,
  bool checkOnly = false,
}) {
  if (environment['CI'] == 'true' ||
      environment['FUSHI_HEAVY'] == 'off' ||
      (environment['DIST_CHECKOUT'] ?? '').isNotEmpty ||
      (environment['FUSHI_HEAVY_LEASE'] ?? '').isNotEmpty ||
      environment.containsKey('FUSHI_SCHED_NO_CLOUD') ||
      environment.containsKey('FUSHI_SCHED_GATE_CODEX')) {
    return _local;
  }
  try {
    final String? root = heavyProjectRoot(command, cwd: cwd);
    if (root == null) return _local;
    final HeavyProject? project = HeavyProject.at(root);
    if (project == null) return _local;
    final HeavyProjectStore store = HeavyProjectStore(stateDir);
    final HeavyProjectRecord? record = store.read(project.id);
    if (record?.choice == HeavyProjectChoice.local) return _local;
    HeavyGuestTarget? target = heavyProjectCandidate(
      command,
      cwd: cwd,
      projectId: project.id,
      checkOnly: checkOnly,
    );
    // A request for local artifacts can still reveal a project worth
    // asking about. Never treat that as consent to discard these outputs.
    final bool preview =
        target == null &&
        !checkOnly &&
        mayAsk &&
        heavyProjectToolCommand(command);
    if (preview) {
      target = heavyProjectCandidate(
        command,
        cwd: cwd,
        projectId: project.id,
        checkOnly: true,
      );
      if (target?.tool?.spec.verb.endsWith('-build') != true) return _local;
    }
    if (target == null) return _local;
    final HeavyGuestCommand run = heavyGuestCommand(
      command,
      target,
      environment: environment,
      checkOnly: checkOnly || preview,
    );
    if (run.here != null ||
        !target.repo.allows(target.dir, run.verb, run.args)) {
      return _local;
    }
    final HeavyProjectCloud? cloud = HeavyProjectCloud.read(workersConfig);
    if (cloud == null) return _local;
    if (record != null && record.allowed && record.destination == cloud.key) {
      return preview ? _local : (approved: target, notice: null);
    }
    if (!mayAsk) return _local;
    return (
      approved: null,
      notice: store.notice(project, cloud, heavyGuestDisplay(run.verb)),
    );
  } on FileSystemException {
    return _local;
  } on FormatException {
    return _local;
  }
}

/// Only a bounded display name and a catalogued operation reach the agent.
/// Neither arbitrary command parameters, local paths nor Git URLs are chat
/// messages. No files are read into a snapshot to answer this question.
String heavyProjectNotice(HeavyProjectRecord r) =>
    '项目「${r.name}」(${r.code}) 的 ${r.task} 本次在本机运行。'
    '以后允许这个仓库及其工作树的测试、检查和只验编译任务上云吗？需要本地产物时仍在本机运行。'
    '调度器会按需把工作区快照'
    '（含未提交修改、未忽略的新文件，不含原提交历史）发往配置的私有 GitHub 信箱，供 ${r.providers} 云机运行。'
    '云机可能按需下载工具链。可选“允许上云”“只在本机”或“稍后决定”（7 天）。未选择不上传。';
