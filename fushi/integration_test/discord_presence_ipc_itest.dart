// Discord 动态端到端探针（Windows）：真 app + 真 Rust IPC 客户端 + 真命名管道，对面是本文件
// 内嵌的假 Discord（PowerShell 命名管道服务端，记下收到的每一帧）。断言只看管道上真的到了
// 什么：公开书发出去、私密 / NSFW 不发、正在显示的书改私密立刻清空、「状态里的名字」设为
// 都不显示时不带标题与 Fushi 图、关总开关断开连接。
//
// 跑法（真 Discord 必须先完全退出，否则它占着 discord-ipc-0）：
//   tool/run_windows_itest.ps1 integration_test/discord_presence_ipc_itest.dart \
//     -DartDefine FUSHI_DISCORD_APP_ID=1234567890123456789
//
// 不验 Discord 自己怎么渲染、也不验真 Discord 认不认 `name`——那要维护者的真应用 ID。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_core/fushi_core.dart';

import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _appId = String.fromEnvironment('FUSHI_DISCORD_APP_ID');
const String _bookTitle = 'Pagination Test Book';

/// 假 Discord 收到的一帧（op -1 = 服务端自己记的连上 / 断开）。
class _Frame {
  _Frame(this.op, this.text);

  final int op;
  final String text;

  Map<String, Object?>? get json {
    if (op < 0 || text.isEmpty) return null;
    try {
      return jsonDecode(text) as Map<String, Object?>;
    } on FormatException {
      return null;
    }
  }

  bool get isSetActivity => op == 1 && json?['cmd'] == 'SET_ACTIVITY';

  /// SET_ACTIVITY 的 activity；清空时为 null。
  Map<String, Object?>? get activity {
    final Object? args = json?['args'];
    if (args is! Map<String, Object?>) return null;
    return args['activity'] as Map<String, Object?>?;
  }

  bool get isClear => isSetActivity && activity == null;
  bool get isShown => isSetActivity && activity != null;

  @override
  String toString() => 'op=$op $text';
}

/// PowerShell 命名管道服务端：握手回 READY、SET_ACTIVITY 按 nonce 回 ack、PING 回 PONG。
/// 管道里已有 discord-ipc-*（真 Discord 在跑）时退出码 3。
const String _fakeDiscordScript = r'''
param([string]$Log, [string]$Ready)
$ErrorActionPreference = 'Stop'
$enc = New-Object System.Text.UTF8Encoding($false)
function Note([int]$op, [string]$text) {
  $ms = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  $line = ($text -replace "`r|`n", ' ')
  [System.IO.File]::AppendAllText($Log, "$ms`t$op`t$line`n", $enc)
}
function ReadExact($s, [int]$n) {
  $buf = New-Object byte[] $n
  $off = 0
  while ($off -lt $n) {
    $r = $s.Read($buf, $off, $n - $off)
    if ($r -le 0) { return $null }
    $off += $r
  }
  return ,$buf
}
function WriteFrame($s, [int]$op, [string]$json) {
  $p = $enc.GetBytes($json)
  $h = New-Object byte[] 8
  [BitConverter]::GetBytes([uint32]$op).CopyTo($h, 0)
  [BitConverter]::GetBytes([uint32]$p.Length).CopyTo($h, 4)
  $s.Write($h, 0, 8)
  $s.Write($p, 0, $p.Length)
  $s.Flush()
}
try {
  if ([System.IO.Directory]::GetFiles('\\.\pipe\') -match 'discord-ipc-') { exit 3 }
} catch { }
$first = $true
while ($true) {
  $s = New-Object System.IO.Pipes.NamedPipeServerStream('discord-ipc-0', [System.IO.Pipes.PipeDirection]::InOut, 1, [System.IO.Pipes.PipeTransmissionMode]::Byte)
  if ($first) { [System.IO.File]::WriteAllText($Ready, 'ready'); $first = $false }
  $s.WaitForConnection()
  Note -1 'connected'
  try {
    while ($true) {
      $h = ReadExact $s 8
      if ($null -eq $h) { break }
      $op = [BitConverter]::ToUInt32($h, 0)
      $len = [BitConverter]::ToUInt32($h, 4)
      $json = ''
      if ($len -gt 0) {
        $p = ReadExact $s $len
        if ($null -eq $p) { break }
        $json = $enc.GetString($p)
      }
      Note $op $json
      if ($op -eq 0) {
        WriteFrame $s 1 '{"cmd":"DISPATCH","evt":"READY","nonce":null,"data":{"v":1,"config":{},"user":{"id":"1","username":"fake"}}}'
      } elseif ($op -eq 1) {
        $nonce = ''
        if ($json -match '"nonce":"([^"]*)"') { $nonce = $Matches[1] }
        WriteFrame $s 1 ('{"cmd":"SET_ACTIVITY","evt":null,"nonce":"' + $nonce + '","data":{}}')
      } elseif ($op -eq 3) {
        WriteFrame $s 4 $json
      } elseif ($op -eq 2) {
        break
      }
    }
  } catch {
    Note -2 $_.Exception.Message
  } finally {
    $s.Dispose()
    Note -1 'disconnected'
  }
}
''';

class _FakeDiscord {
  _FakeDiscord._(this._process, this._log);

  final Process _process;
  final File _log;

  static Future<_FakeDiscord> start() async {
    final Directory dir = await Directory.systemTemp.createTemp('fake-discord');
    final File script = File('${dir.path}${Platform.pathSeparator}fake.ps1')
      ..writeAsStringSync(_fakeDiscordScript);
    final File log = File('${dir.path}${Platform.pathSeparator}frames.log');
    final File ready = File('${dir.path}${Platform.pathSeparator}ready');
    final Process process = await Process.start('powershell.exe', <String>[
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      script.path,
      '-Log',
      log.path,
      '-Ready',
      ready.path,
    ]);
    int? exitCode;
    unawaited(process.exitCode.then((int c) => exitCode = c));
    for (int i = 0; i < 100 && !ready.existsSync(); i++) {
      if (exitCode != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    if (exitCode == 3) {
      fail('discord-ipc-* already exists: quit the real Discord first.');
    }
    if (!ready.existsSync()) {
      process.kill();
      fail('fake Discord did not start (exit=$exitCode)');
    }
    return _FakeDiscord._(process, log);
  }

  List<_Frame> frames() {
    if (!_log.existsSync()) return <_Frame>[];
    return <_Frame>[
      for (final String line in _log.readAsLinesSync())
        if (line.split('\t').length >= 3)
          _Frame(
            int.parse(line.split('\t')[1]),
            line.split('\t').sublist(2).join('\t'),
          ),
    ];
  }

  /// 等第 [from] 帧之后出现满足 [test] 的帧（期间 pump，让 app 的事件循环转起来）。
  Future<_Frame?> waitFor(
    WidgetTester tester,
    bool Function(_Frame f) test, {
    required int from,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final DateTime end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      final List<_Frame> all = frames();
      for (int i = from; i < all.length; i++) {
        if (test(all[i])) return all[i];
      }
      await tester.pump(const Duration(milliseconds: 500));
    }
    return null;
  }

  /// 在 [window] 里看第 [from] 帧之后有没有出现满足 [test] 的帧（用于「不该发」）。
  Future<List<_Frame>> collect(
    WidgetTester tester, {
    required int from,
    required Duration window,
  }) async {
    final DateTime end = DateTime.now().add(window);
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    final List<_Frame> all = frames();
    return all.length > from ? all.sublist(from) : <_Frame>[];
  }

  int get count => frames().length;

  void stop() => _process.kill();
}

Future<void> _popRoute(WidgetTester tester, AppModel appModel) async {
  await appModel.navigatorKey.currentState?.maybePop();
  for (int i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Discord activity over a real pipe: public shown, private / NSFW never sent, '
    'settings respected, switch off disconnects',
    (WidgetTester tester) async {
      expect(
        _appId,
        isNotEmpty,
        reason: 'run with -DartDefine FUSHI_DISCORD_APP_ID=<digits>',
      );
      final _FakeDiscord discord = await _FakeDiscord.start();
      try {
        await launchFushiTestApp();
        expect(await waitForHome(tester), isTrue);
        final AppModel appModel = await readyAppModel(tester);
        final FushiDatabase db = appModel.database;

        // 0. 默认关（拍板 pr4659）：假 Discord 的管道已开着，启动时只提示一次「可以开启」，
        // 不连接、不发任何帧；用户点开启（这里直接写偏好）之后才连。
        for (int i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 250));
        }
        expect(appModel.prefsRepo.discordPresenceEnabled, isFalse);
        expect(
          appModel.prefsRepo.discordPresenceOfferShown,
          isTrue,
          reason: 'running Discord detected -> one-time offer to turn it on',
        );
        expect(discord.count, 0, reason: 'nothing reaches Discord while off');
        await captureFlutterFrame(tester, '00-offer');
        await appModel.prefsRepo.setDiscordPresenceEnabled(true);

        final String pub = await seedReaderBook(tester, fileName: 'pub.epub');
        final String priv = await seedReaderBook(tester, fileName: 'priv.epub');
        final String nsfw = await seedReaderBook(tester, fileName: 'nsfw.epub');
        expect(<String>{pub, priv, nsfw}.length, 3, reason: 'distinct keys');
        await db.setMediaPrivate(TagHostKind.epub, priv, true);
        await db.setMediaNsfw(TagHostKind.epub, nsfw, true);
        await tester.pump(const Duration(seconds: 1));

        // 1. 公开书：握手带应用 ID，发出标题 + 书本角标，默认不带 name。
        int mark = discord.count;
        await openBookViaProductionPath(tester, pub);
        final _Frame? hello = await discord.waitFor(
          tester,
          (_Frame f) => f.op == 0,
          from: mark,
        );
        expect(hello, isNotNull, reason: 'handshake reached the pipe');
        expect(hello!.json?['client_id'], _appId);
        final _Frame? shown = await discord.waitFor(
          tester,
          (_Frame f) => f.isShown,
          from: mark,
        );
        expect(shown, isNotNull, reason: 'public book is sent');
        final Map<String, Object?> activity = shown!.activity!;
        debugPrint('[discord-probe] public: ${jsonEncode(activity)}');
        expect(activity['type'], 0);
        expect(activity['details'], _bookTitle);
        expect(activity.containsKey('name'), isFalse);
        expect(
          (activity['assets']! as Map<String, Object?>)['small_image'],
          'mode_book',
        );
        expect(activity.containsKey('buttons'), isFalse);
        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        await captureFlutterFrame(tester, '01-public-book');

        // 2. 正在显示的书改私密：立刻清空。
        mark = discord.count;
        await db.setMediaPrivate(TagHostKind.epub, pub, true);
        final _Frame? cleared = await discord.waitFor(
          tester,
          (_Frame f) => f.isClear,
          from: mark,
          timeout: const Duration(seconds: 10),
        );
        expect(cleared, isNotNull, reason: 'marking it private clears');
        expect(
          discord
              .frames()
              .sublist(mark)
              .where((_Frame f) => f.isShown)
              .toList(),
          isEmpty,
        );

        // 3. 改回公开：重新发出（节流窗口 15 s 内只发最新的）。
        mark = discord.count;
        await db.setMediaPrivate(TagHostKind.epub, pub, false);
        expect(
          await discord.waitFor(tester, (_Frame f) => f.isShown, from: mark),
          isNotNull,
          reason: 'public again is sent again',
        );

        // 4. 名字「都不显示」+ 详略「只说在做哪类事」：无标题、无 Fushi 图。
        mark = discord.count;
        await appModel.prefsRepo.setDiscordPresenceName('none');
        await appModel.prefsRepo.setDiscordPresenceDetail('kind');
        final _Frame? neutral = await discord.waitFor(
          tester,
          (_Frame f) =>
              f.isShown &&
              f.activity!.containsKey('name') &&
              !f.text.contains(_bookTitle),
          from: mark,
        );
        expect(neutral, isNotNull, reason: 'neutral status sent');
        debugPrint('[discord-probe] neutral: ${jsonEncode(neutral!.activity)}');
        expect(neutral.activity!.containsKey('assets'), isFalse);
        expect(neutral.text.toLowerCase(), isNot(contains('fushi')));
        await appModel.prefsRepo.setDiscordPresenceName('fushi');
        await appModel.prefsRepo.setDiscordPresenceDetail('full');

        // 5. 关掉阅读器：清空。
        mark = discord.count;
        await _popRoute(tester, appModel);
        expect(
          await discord.waitFor(
            tester,
            (_Frame f) => f.isClear,
            from: mark,
            timeout: const Duration(seconds: 10),
          ),
          isNotNull,
          reason: 'closing the reader clears',
        );

        // 6. 私密书、NSFW 书：开着 20 s，管道上一条可见状态都没有。
        for (final (String key, String label) in <(String, String)>[
          (priv, 'private'),
          (nsfw, 'nsfw'),
        ]) {
          mark = discord.count;
          await openBookViaProductionPath(tester, key);
          final List<_Frame> during = await discord.collect(
            tester,
            from: mark,
            window: const Duration(seconds: 20),
          );
          expect(
            during.where((_Frame f) => f.isShown).toList(),
            isEmpty,
            reason: '$label book must never be sent',
          );
          if (label == 'nsfw') {
            await captureFlutterFrame(tester, '02-nsfw-book-open');
            // 对照：同一本去掉 NSFW 就会发——证明上面是被隐私闸拦下的。
            mark = discord.count;
            await db.setMediaNsfw(TagHostKind.epub, nsfw, false);
            expect(
              await discord.waitFor(
                tester,
                (_Frame f) => f.isShown,
                from: mark,
              ),
              isNotNull,
              reason: 'same book without NSFW is sent (positive control)',
            );
          }
          await _popRoute(tester, appModel);
        }

        // 7. 关总开关：断开连接。
        mark = discord.count;
        await openBookViaProductionPath(tester, pub);
        await discord.waitFor(tester, (_Frame f) => f.isShown, from: mark);
        mark = discord.count;
        await appModel.prefsRepo.setDiscordPresenceEnabled(false);
        expect(
          await discord.waitFor(
            tester,
            (_Frame f) => f.op == -1 && f.text == 'disconnected',
            from: mark,
            timeout: const Duration(seconds: 10),
          ),
          isNotNull,
          reason: 'switching off disconnects',
        );
        await _popRoute(tester, appModel);
      } finally {
        for (final _Frame f in discord.frames()) {
          debugPrint('[discord-probe] frame $f');
        }
        discord.stop();
      }
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
