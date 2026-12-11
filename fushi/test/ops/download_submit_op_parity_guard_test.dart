// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/fushi_engine/lib/sync/**

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';

/// 拍板台 q0otHl9KCO：「下载动画」对话框能把种子交给下载管线，CLI / 控制通道却没有对应
/// 操作——界面里能下的东西，CLI 下不了。这一类缺口的机制是「界面直接调下载管线的提交
/// 函数，操作面上没人调它」，这里把它卡住：
///
/// 下面每个**提交函数**（把东西交给下载管线 / 订阅表的唯一入口），只要 `lib/` 的界面代码
/// （`lib/src/ops/`、`lib/src/sync/` 以外）调了它，操作面（app 控制通道 `lib/src/ops/`、
/// app 当 host 的 `lib/src/sync/`、engine 的跨宿主操作 `packages/fushi_engine/lib/sync/`）
/// 就必须也调它；做不到的在值里写明由哪条操作覆盖（`covered:`）或为什么只能界面做
/// （`ui-only:`）。新加一个提交函数就在这里加一行。
const Map<String, String?> _submitFunctions = <String, String?>{
  // 发现页 / 资源搜索页 / 「下载动画」对话框的「下载」：video.discovery.acquire。
  'enqueueLocalVideoDownload': null,
  // 下载页「添加任务」（磁链 / .torrent）：downloads.job.add。
  'enqueueManual': null,
  // 「下载并订阅」：订阅表由 downloads.subscription.create（`fushi_cli sub create`）按作品
  // 身份 + 版本过滤（字幕组 / 分辨率，取自资源列表的挑选信息）建同一张表。
  'createLocalVideoDownloadSubscription':
      'covered: fushi_cli sub create（downloads.subscription.create）',
};

/// 操作面目录（相对 `fushi/`）。
const List<String> _opSurfaceDirs = <String>[
  'lib/src/ops',
  'lib/src/sync',
  '../packages/fushi_engine/lib/sync',
];

List<File> _dartFiles(String dir) => <File>[
  for (final FileSystemEntity e in Directory(dir).listSync(recursive: true))
    if (e is File && e.path.endsWith('.dart') && !e.path.endsWith('.g.dart')) e,
];

String _posix(String path) => path.replaceAll(r'\', '/');

bool _isOpSurface(SourceFile f) {
  final String path = f.path;
  return _opSurfaceDirs.any((String dir) => path.startsWith('$dir/'));
}

/// [source] 里对 [name] 的调用（`name(` / `.name(`，不算声明与注释）。
bool _calls(String source, String name) {
  final RegExp call = RegExp('(^|[^A-Za-z0-9_])${RegExp.escape(name)}\\(');
  for (final String line in maskComments(source).split('\n')) {
    final String trimmed = line.trimLeft();
    // 声明：`Future<…> name(` 行首是返回类型。
    if (RegExp(
      '^(Future|Stream|void|[A-Z][A-Za-z0-9_<>?, ]*)\\s+'
      '${RegExp.escape(name)}\\(',
    ).hasMatch(trimmed)) {
      continue;
    }
    if (call.hasMatch(line)) return true;
  }
  return false;
}

void main() {
  final List<SourceFile> appLib = dartSourcesUnder('lib');
  final List<File> opSurface = <File>[
    for (final String dir in _opSurfaceDirs) ..._dartFiles(dir),
  ];

  for (final MapEntry<String, String?> entry in _submitFunctions.entries) {
    final String name = entry.key;
    test('提交函数 $name：界面调了它，操作面也要调（或写明由谁覆盖）', () {
      final List<String> uiCallers = <String>[
        for (final SourceFile f in appLib)
          if (!_isOpSurface(f) && _calls(f.text, name)) f.path,
      ];
      final List<String> opCallers = <String>[
        for (final File f in opSurface)
          if (_calls(f.readAsStringSync(), name)) _posix(f.path),
      ];
      final String? reason = entry.value;
      if (reason == null) {
        if (uiCallers.isEmpty) return;
        expect(
          opCallers,
          isNotEmpty,
          reason:
              '$name 被界面调用（$uiCallers），但 CLI / 控制通道 / AI 没有任何操作调它：'
              '声明一条 OpSpec 并在 lib/src/ops/ 里 bind 到它，或在 _submitFunctions 写明'
              '由哪条操作覆盖',
        );
      } else {
        expect(
          reason.startsWith('covered:') || reason.startsWith('ui-only:'),
          isTrue,
          reason: '$name 的登记理由要以 covered: / ui-only: 开头：$reason',
        );
        expect(uiCallers, isNotEmpty, reason: '$name 已没有界面调用方，删掉这条登记');
      }
    });
  }

  test('扫描器自检：已知调用点都认得出来', () {
    expect(
      _calls(
        File('lib/src/ops/ctl_video_discovery_routes.dart').readAsStringSync(),
        'enqueueLocalVideoDownload',
      ),
      isTrue,
    );
    expect(
      _calls(
        File(
          'lib/src/pages/implementations/anime_download_dialog.dart',
        ).readAsStringSync(),
        'enqueueLocalVideoDownload',
      ),
      isTrue,
    );
    expect(
      _calls(
        File(
          '../packages/fushi_engine/lib/media/video/download/'
          'video_discovery_submit.dart',
        ).readAsStringSync(),
        'enqueueLocalVideoDownload',
      ),
      isFalse,
      reason: '声明本身不算调用',
    );
  });
}
