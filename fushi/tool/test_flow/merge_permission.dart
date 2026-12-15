// Who may be merged ("合并 PR 看作者", 拍板 infra-pr-merge-gate-prt-policy):
// the one rule tool/local_gate.dart applies before anything of a pull
// request runs on this machine, and the scheduler daemon's automatic gate
// claims (sched/sched_auto_gate.dart) apply before they start a gate run at
// all. One implementation, so the two cannot drift; local_gate.dart
// re-exports it.

/// The merge allowlist's single source of truth: `ALLOWED_AUTHORS` in this
/// workflow (pinned by fushi/test/tools/pr_merge_gate_allowlist_guard_test.dart).
/// Read from the PR's *base* ref, never from the PR's own head: a PR must not be
/// able to put its author on the list.
const String kMergeAllowlistWorkflow = '.github/workflows/pr-merge-gate.yml';

/// The one way past the allowlist: a user with write access labels the PR.
const String kMergeApprovalLabel = 'merge-approved';

/// The logins in `ALLOWED_AUTHORS: '<a> <b>'` of [workflowYaml]; null when the
/// line is missing (the caller must treat that as "nobody is allowed").
List<String>? parseMergeAllowlist(String workflowYaml) {
  final RegExpMatch? m = RegExp(
    r"ALLOWED_AUTHORS:\s*'([^']*)'",
  ).firstMatch(workflowYaml);
  if (m == null) return null;
  return m
      .group(1)!
      .split(RegExp(r'\s+'))
      .where((String s) => s.isNotEmpty)
      .toList();
}

/// Whether a PR by [author] carrying [labels] may get `gate` (and so be merged):
/// the author is on [allowlist] (GitHub logins compare case-insensitively), or
/// the PR carries [kMergeApprovalLabel]. Returns null when permitted, else the
/// reason. Same rule as pr-merge-gate.yml's author-allowlist job and main.yml's
/// gate-status job ("合并 PR 看作者").
String? mergeNotPermittedReason({
  required String author,
  required List<String> labels,
  required List<String>? allowlist,
}) {
  final String a = author.toLowerCase();
  if (allowlist != null && allowlist.any((String s) => s.toLowerCase() == a)) {
    return null;
  }
  if (labels.contains(kMergeApprovalLabel)) return null;
  return allowlist == null
      ? 'no ALLOWED_AUTHORS in $kMergeAllowlistWorkflow on the base ref, and no '
            "'$kMergeApprovalLabel' label"
      : "PR author '$author' is not on the merge allowlist "
            "(${allowlist.join(' ')}) and the PR has no '$kMergeApprovalLabel' "
            'label: a user with write access must review it and add the label';
}
