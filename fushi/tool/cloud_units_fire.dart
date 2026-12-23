// The hosted side of the Claude cloud machines (test_flow/cloud_units.dart
// has the design): the plan job of a full main.yml run asks for some when the
// hosted runners are backed up. Only dart:* imports: it runs with a bare Dart
// SDK and no pub get.
//
//   dart tool/cloud_units_fire.dart --workflow=<main.yml>
//
// Environment: GITHUB_REPOSITORY, GITHUB_RUN_ID, GH_TOKEN (actions: read),
// PR_NUMBER; CLOUD_UNITS_FIRE_URL and CLOUD_UNITS_FIRE_TOKEN, the API trigger
// of the owner's scheduled task (docs/agent/cloud-units.md); CLOUD_UNITS_MAX,
// the most machines per run.
//
// Always exits 0: asking for help must not be able to fail the run it is
// meant to help. Without a trigger configured it says so and does nothing.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'test_flow/cloud_units.dart';
import 'test_flow/gh.dart';
import 'test_flow/unit_status.dart' show parseUnitShardCount;

Future<void> main(List<String> args) async {
  final Map<String, String> env = Platform.environment;
  try {
    final String result = await fireCloudUnits(
      env: env,
      workflow: File(_workflowPath(args)).readAsStringSync(),
      now: DateTime.now().toUtc(),
      gh: runGh,
      post: postCloudFire,
    );
    stdout.writeln('::notice title=Claude cloud machines::$result');
  } on Object catch (e) {
    // The token is in no exception text: it only ever goes into a header.
    stdout.writeln(
      '::warning title=Claude cloud machines::none asked for, the hosted '
      'shards run everything ($e)',
    );
  }
  exit(0);
}

String _workflowPath(List<String> args) {
  const String flag = '--workflow=';
  if (args.length == 1 && args.single.startsWith(flag)) {
    return args.single.substring(flag.length);
  }
  throw const FormatException('usage: cloud_units_fire.dart --workflow=<yml>');
}

typedef CloudFirePost =
    Future<({int status, String body})> Function(
      Uri url,
      String token,
      String text,
    );

/// Asks for as many machines as [cloudMachineCount] says and returns what
/// happened, in one line.
Future<String> fireCloudUnits({
  required Map<String, String> env,
  required String workflow,
  required DateTime now,
  required Future<ProcessResult> Function(List<String> args) gh,
  required CloudFirePost post,
}) async {
  final String url = env['CLOUD_UNITS_FIRE_URL'] ?? '';
  final String token = env['CLOUD_UNITS_FIRE_TOKEN'] ?? '';
  if (url.isEmpty || token.isEmpty) return 'no trigger configured';
  final Uri target = Uri.parse(url);
  if (!isCloudFireUrl(target)) {
    throw const FormatException('CLOUD_UNITS_FIRE_URL is not a fire URL');
  }
  final int? pr = int.tryParse(env['PR_NUMBER'] ?? '');
  if (pr == null || pr <= 0) return 'not a pull request run';
  final int units = parseUnitShardCount(workflow) ?? 0;
  final int max =
      int.tryParse(env['CLOUD_UNITS_MAX'] ?? '') ?? kCloudUnitsDefaultMax;

  final ProcessResult run = await gh(<String>[
    'api',
    'repos/${env['GITHUB_REPOSITORY']}/actions/runs/${env['GITHUB_RUN_ID']}',
    '--jq',
    '.run_started_at',
  ]);
  if (run.exitCode != 0) {
    throw ProcessException('gh', const <String>[], '${run.stderr}');
  }
  // This very job had to wait for a runner like the shards will: how long is
  // the one measurement of the queue that costs nothing.
  final Duration waited = now.difference(
    DateTime.parse('${run.stdout}'.trim()),
  );
  final int machines = cloudMachineCount(
    queueWait: waited,
    units: units,
    max: max,
  );
  if (machines == 0) {
    return 'not needed, this run waited ${waited.inMinutes} min for a runner';
  }
  int started = 0;
  for (int i = 0; i < machines; i++) {
    final ({int status, String body}) r = await post(
      target,
      token,
      cloudUnitsRequest(pr: pr, lane: CloudLane(i, machines)),
    );
    // Not retried: a start has no idempotency key, a second try after an
    // unclear answer could start a second machine.
    if (r.status != 200) {
      return 'started $started of $machines, then HTTP ${r.status}';
    }
    started++;
  }
  return 'started $started after ${waited.inMinutes} min in the queue';
}

/// The one shape a trigger URL has (Claude Platform docs, "Trigger a routine
/// through the API"). The token goes nowhere else.
bool isCloudFireUrl(Uri url) =>
    url.scheme == 'https' &&
    url.host == 'api.anthropic.com' &&
    !url.hasPort &&
    url.userInfo.isEmpty &&
    RegExp(
      r'^/v1/claude_code/routines/trig_[0-9A-Za-z]+/fire$',
    ).hasMatch(url.path);

Future<({int status, String body})> postCloudFire(
  Uri url,
  String token,
  String text,
) async {
  final HttpClient client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15);
  try {
    final HttpClientRequest request = await client.postUrl(url)
      ..followRedirects = false;
    request.headers
      ..set('authorization', 'Bearer $token')
      ..set('anthropic-version', '2023-06-01')
      ..set('anthropic-beta', 'experimental-cc-routine-2026-04-01')
      ..contentType = ContentType.json;
    request.write(jsonEncode(<String, String>{'text': text}));
    final HttpClientResponse response = await request.close().timeout(
      const Duration(seconds: 30),
    );
    return (
      status: response.statusCode,
      body: await response.transform(utf8.decoder).join(),
    );
  } finally {
    client.close(force: true);
  }
}
