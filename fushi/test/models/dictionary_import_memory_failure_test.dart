// 批量词典导入的失败口径（BUG-082 逐本收集 + 原生库加载失败不当业务失败）：走真实
// importFromDirectory → importFromFile 的循环，只把末端逐本的 native 导入换成按文件名抛出
// 指定失败的假实现。
//
// - 内存耗尽（OutOfMemoryError）：这一本记成失败、提示一次内存模式，接着导下一本；
// - 其余 Error（原生库加载失败一族）：原样抛出、整批中止，不包成「这一本导入失败」。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/dictionary_import_manager.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:path/path.dart' as p;

/// 模拟原生库加载失败（`Error` 一族，与 `Fushi*UnavailableError` 同形）。
final class _LoadFailure extends Error {
  @override
  String toString() => '_LoadFailure: libfushidicts';
}

const FushiImportResult _nativeRejected = FushiImportResult(
  success: false,
  title: '',
  termCount: 0,
  metaCount: 0,
  freqCount: 0,
  pitchCount: 0,
  mediaCount: 0,
  kanjiCount: 0,
  detectedType: '',
  error: 'bad bank',
);

/// 逐本 native 导入换成按文件名抛出指定失败（其余链路是真实实现）。
class _FailingNativeManager extends DictionaryImportManager {
  _FailingNativeManager({
    required super.dictRepo,
    required super.resourceDirectory,
    required this.failures,
  }) : super(formats: const <String, DictionaryFormat>{});

  final Map<String, Object Function()> failures;
  final List<String> nativeCalls = <String>[];

  @override
  Future<FushiImportResult> nativeImport({
    required String zipPath,
    required String outputDir,
    required String breadcrumbDir,
  }) async {
    final String name = p.basenameWithoutExtension(zipPath);
    nativeCalls.add(name);
    final Object failure = failures[name]!();
    if (failure is FushiImportResult) return failure;
    throw failure;
  }
}

typedef _Run = ({
  DictionaryImportManager manager,
  Directory batch,
  List<String> nativeCalls,
});

/// 一个批量目录：每个名字一本最小的 Yomitan zip；[failures] 按文件名决定 native 怎么失败。
Future<_Run> _setUp(Map<String, Object Function()> failures) async {
  final Directory scratch = Directory.systemTemp.createTempSync(
    'fushi-dict-oom-',
  );
  addTearDown(() => scratch.deleteSync(recursive: true));
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final DictionaryRepository repo = DictionaryRepository(db);
  addTearDown(repo.dispose);
  final Directory batch = Directory(p.join(scratch.path, 'batch'))
    ..createSync();
  for (final String name in failures.keys) {
    final Archive zip = Archive();
    final List<int> index = utf8.encode('{"title":"$name","format":3}');
    zip.addFile(ArchiveFile('index.json', index.length, index));
    File(
      p.join(batch.path, '$name.zip'),
    ).writeAsBytesSync(ZipEncoder().encode(zip)!);
  }
  final Directory resources = Directory(p.join(scratch.path, 'resources'))
    ..createSync();
  final _FailingNativeManager manager = _FailingNativeManager(
    dictRepo: repo,
    resourceDirectory: resources,
    failures: failures,
  );
  return (manager: manager, batch: batch, nativeCalls: manager.nativeCalls);
}

Future<void> _importBatch(_Run run, {required VoidCallback onMemoryError}) {
  final ValueNotifier<String> progress = ValueNotifier<String>('');
  final ValueNotifier<int?> count = ValueNotifier<int?>(null);
  final ValueNotifier<int?> total = ValueNotifier<int?>(null);
  addTearDown(progress.dispose);
  addTearDown(count.dispose);
  addTearDown(total.dispose);
  return run.manager.importFromDirectory(
    directory: run.batch,
    progressNotifier: progress,
    countNotifier: count,
    totalNotifier: total,
    onImportSuccess: () {},
    lowMemoryMode: false,
    onMemoryError: onMemoryError,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    const MethodChannel toast = MethodChannel('PonnamKarthik/fluttertoast');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(toast, (MethodCall _) async => true);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(toast, null),
    );
  });

  test('内存耗尽：这一本记成失败、提示一次内存模式，接着导下一本', () async {
    final _Run run = await _setUp(<String, Object Function()>{
      'a_big': OutOfMemoryError.new,
      'b_bad': () => _nativeRejected,
    });
    int memoryHints = 0;

    await _importBatch(run, onMemoryError: () => memoryHints++);

    expect(run.nativeCalls, <String>[
      'a_big',
      'b_bad',
    ], reason: 'OOM 的那本之后批量继续，下一本照样进 native');
    expect(memoryHints, 1);
  });

  test('原生库加载失败（其余 Error）：原样抛出、整批中止，不当成这一本失败', () async {
    final _Run run = await _setUp(<String, Object Function()>{
      'a_unloadable': _LoadFailure.new,
      'b_never': () => _nativeRejected,
    });
    int memoryHints = 0;

    await expectLater(
      _importBatch(run, onMemoryError: () => memoryHints++),
      throwsA(isA<_LoadFailure>()),
    );
    expect(run.nativeCalls, <String>['a_unloadable']);
    expect(memoryHints, 0);
  });
}
