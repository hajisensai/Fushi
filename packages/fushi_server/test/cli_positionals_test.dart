/// 多给的位置参数一律是用法错误，在线（ctl）与离线命令都是；删除 / 吊销没有 `--yes`、
/// 或参数是空的，什么都不动（BUG-6840）。
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/interconnect_extension_tokens.dart';
import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:fushi_server/src/commands/cli_positionals.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'command_harness.dart';

/// ctl 里真的收变长位置参数的命令（`upload` 是多请求命令，不经这里探）。
const Set<String> _variadicCtl = <String>{
  'srs deck-order',
  'srs merge',
  'srs not-duplicate',
  'srs notes',
  'srs set-deck-order',
};

const Set<String> _variadicOffline = <String>{
  'discover search',
  'import auto',
  'import epub',
  'import manga',
  'import text',
  'manga panels',
  'ocr screen',
  'subgen',
};

void main() {
  test('ctl：每条命令在拼得出请求的参数后面再多一个就拼不出', () {
    final ArgParser parser = buildCtlParser();
    final List<ArgResults> options = <ArgResults>[
      for (final List<String> argv in <List<String>>[
        <String>[
          '-q', 'x', '--provider', 'anidb', '--external-id', '1', //
          '--episode-group', 'g', '--feature', 'f', '--user', 'u',
          '--value', 'v', '--note', 'n', '--keep', 'current',
          '--new-order', SrsDeckOps.newOrder.enumValues!.first,
        ],
        <String>['--all'],
        <String>[],
      ])
        parser.parse(<String>['--yes', ...argv]),
    ];
    final Set<String> variadic = <String>{};
    final List<String> unprobed = <String>[];
    for (final CtlCommandGroup group in kServerCtlGroups) {
      for (final CtlCommandSpec spec in group.commands) {
        if (spec.run != null && spec.runWhen == null) continue;
        final String label = '${group.name} ${spec.name}'.trim();
        bool builds(ArgResults option, List<String> rest) {
          try {
            spec.request(
              CtlCommandContext(
                option,
                rest: rest,
                surface: CtlSurface.server,
                err: StringBuffer(),
                readSecret: (String _) => 'x',
              ),
            );
            return true;
          } on CtlUsageError {
            return false;
          }
        }

        bool probed = false;
        for (final ArgResults option in options) {
          for (final List<String> base in <List<String>>[
            <String>[],
            <String>['a'],
            <String>['1', '2'],
            <String>['on'],
            <String>['a', 'on'],
            <String>['{}'],
            <String>['{"name":"m"}'],
            <String>['a', '{}'],
            <String>['book', 'a'],
            <String>['subdl', 'on'],
            <String>['subdl'],
            <String>['keep'],
            <String>[kSrsCardTypes.first],
            <String>['GET', '/api/admin/x', '{}'],
            for (final String kind in kSrsEntityKinds) <String>[kind, 'a', 'b'],
          ]) {
            if (!builds(option, base)) continue;
            probed = true;
            // 固定个数的命令：收得下 base 时未必到上限（可选参数），一直加到收不下为止。
            final List<String> more = <String>[...base];
            while (builds(option, more) && more.length < 8) {
              more.add('z');
            }
            if (more.length >= 8) variadic.add(label);
          }
        }
        if (!probed) unprobed.add(label);
      }
    }
    expect(unprobed, isEmpty, reason: '探针没拼出这些命令的请求，补一组参数');
    expect(variadic, _variadicCtl);
  });

  group('离线命令', () {
    /// 叶子命令（动词写在位置参数里的展开成「命令 动词」）。
    List<String> leaves() {
      final List<String> labels = <String>[];
      void walk(ArgParser parser, String path) {
        if (parser.commands.isNotEmpty) {
          parser.commands.forEach(
            (String name, ArgParser sub) => walk(sub, '$path $name'.trim()),
          );
          return;
        }
        final List<String> verbs = <String>[
          for (final String k in kCliPositionals.keys)
            if (k.startsWith('$path ')) k,
        ];
        labels.addAll(verbs.isEmpty ? <String>[path] : verbs);
      }

      walk(buildFushiServerCliParser(), '');
      return labels..remove('ctl');
    }

    test('约定表里的命令都存在；变长的只有这几条', () {
      expect(leaves(), containsAll(kCliPositionals.keys));
      expect(<String>{
        for (final MapEntry<String, CliPositionals> e
            in kCliPositionals.entries)
          if (e.value.max == null) e.key,
      }, _variadicOffline);
    });

    test('其余每一条多给一个位置参数都是 64，在开库之前就拒绝', () async {
      final Directory tmp = await Directory.systemTemp.createTemp('fushi_pos_');
      addTearDown(() => tmp.delete(recursive: true));
      for (final String label in leaves()) {
        if (_variadicOffline.contains(label)) continue;
        final int max = kCliPositionals[label]?.max ?? 0;
        expect(
          await runFushiServerCli(<String>[
            '-c',
            p.join(tmp.path, 'none.yaml'),
            ...label.split(' '),
            for (int i = 0; i <= max; i++) 'x$i',
          ]),
          kExitUsage,
          reason: label,
        );
      }
      expect(tmp.listSync(), isEmpty, reason: 'init 也没写出配置');
    });
  });

  group('不可恢复的删除', () {
    late CommandHarness h;
    setUp(() async {
      h = await CommandHarness.create();
      await Directory(p.join(h.dataDir, 'support')).create(recursive: true);
    });
    tearDown(() => h.dispose());
    Future<int> cli(List<String> args) =>
        runFushiServerCli(<String>['-c', h.configFile.path, ...args]);

    test('pair revoke：没 --yes、给了两个、给了空的都不吊销', () async {
      Future<Set<String>> peers() async {
        final FushiDatabase db = h.openDb();
        try {
          return <String>{
            for (final FushiPairedPeerRow r in await db.getPairedPeers())
              r.peerId,
          };
        } finally {
          await db.close();
        }
      }

      final FushiDatabase db = h.openDb();
      for (final String id in <String>['phone', 'tablet']) {
        await db.upsertPairedPeer(
          FushiPairedPeersCompanion.insert(
            peerId: id,
            token: 'tok-$id',
            pairedAtMs: 1,
          ),
        );
      }
      await db.close();
      for (final List<String> bad in <List<String>>[
        <String>['phone'],
        <String>['phone', 'tablet', '--yes'],
        <String>['', '--yes'],
        <String>['--yes'],
      ]) {
        expect(
          await cli(<String>['pair', 'revoke', ...bad]),
          kExitUsage,
          reason: '$bad',
        );
      }
      expect(await peers(), <String>{'phone', 'tablet'});
      expect(await cli(<String>['pair', 'revoke', 'phone', '--yes']), kExitOk);
      expect(await peers(), <String>{'tablet'});

      // 签给浏览器扩展的 token 也在这张表里：离线时照样能按 id 吊销。
      final FushiDatabase again = h.openDb();
      final BrowserExtensionToken extension =
          (await insertBrowserExtensionToken(
            again,
            name: 'Chrome',
            now: DateTime.now(),
          )).entry;
      await again.close();
      expect(await peers(), <String>{'tablet', extension.id});
      expect(
        await cli(<String>['pair', 'revoke', extension.id, '--yes']),
        kExitOk,
      );
      expect(await peers(), <String>{'tablet'});
    });

    test('pair allow-note-purge：只授给「我的设备」，deny 收回', () async {
      final FushiDatabase db = h.openDb();
      final InterconnectOwnerDeviceStore devices = InterconnectOwnerDeviceStore(
        db,
      );
      for (final String id in <String>['phone', 'friend']) {
        await db.upsertPairedPeer(
          FushiPairedPeersCompanion.insert(
            peerId: id,
            token: 'tok-$id',
            pairedAtMs: 1,
          ),
        );
        await devices.setDeviceKeyFingerprint(id, 'key-$id');
      }
      await devices.setOwnerDevicePeer('phone', true);
      await db.close();
      Future<Set<String>> allowed() async {
        final FushiDatabase db = h.openDb();
        try {
          return await InterconnectOwnerDeviceStore(db).srsPurgePeerIds();
        } finally {
          await db.close();
        }
      }

      Future<int> pair(String verb, String id) =>
          cli(<String>['pair', verb, id]);
      expect(await pair('allow-note-purge', 'friend'), kExitFailure);
      expect(await pair('allow-note-purge', 'nobody'), kExitFailure);
      expect(await cli(<String>['pair', 'allow-note-purge']), kExitUsage);
      expect(await allowed(), isEmpty);
      expect(await pair('allow-note-purge', 'phone'), kExitOk);
      expect(await allowed(), <String>{'phone'});
      expect(await pair('deny-note-purge', 'phone'), kExitOk);
      expect(await allowed(), isEmpty);
    });

    test('leaderboard logout：没 --yes 账户文件还在', () async {
      final File account = File(
        p.join(h.dataDir, 'support', 'leaderboard', 'profile_1.json'),
      );
      // 先让一次离线命令把数据目录建好。
      expect(await cli(<String>['status']), kExitOk);
      account
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{}');
      expect(
        await cli(<String>['leaderboard', 'logout', '--profile', '1']),
        kExitUsage,
      );
      expect(account.existsSync(), isTrue);
      expect(
        await cli(<String>['leaderboard', 'logout', '--profile', '1', '-y']),
        kExitOk,
      );
      expect(account.existsSync(), isFalse);
    });

    test('dict rm / sync forget 的空参数是 64', () async {
      expect(await cli(<String>['dict', 'rm', '', '--yes']), kExitUsage);
      expect(await cli(<String>['sync', 'forget', '', '--yes']), kExitUsage);
    });
  });
}
