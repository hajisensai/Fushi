import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/native_attribution_probe.dart';

void main() {
  tearDown(resetNativeAttributionProbe);

  group('线程 stat 解析', () {
    test('线程名带空格与括号：以最后一个 ) 为界，utime+stime 相加', () {
      const String stat =
          '4321 (fushi (rwkv) 3) R 1 2 3 4 5 6 7 8 9 10 150 25 0 0 20 0 1 0';
      final ProcThreadStat? s = parseProcThreadStat(stat);
      expect(s, isNotNull);
      expect(s!.name, 'fushi (rwkv) 3');
      expect(s.state, 'R');
      expect(s.ticks, 175);
    });

    test('字段不够返回 null', () {
      expect(parseProcThreadStat('12 (x) S 1 2'), isNull);
      expect(parseProcThreadStat('garbage'), isNull);
    });
  });

  test('CPU 增量按线程组归并、数字折成 #，按增量排序，新线程按全部累计算', () {
    const ProcThreadStat w0 = ProcThreadStat(
      name: 'DartWorker',
      state: 'S',
      ticks: 100,
    );
    final String? out = describeThreadCpuDelta(
      <int, ProcThreadStat>{
        1: w0,
        2: const ProcThreadStat(name: 'fushi-rwkv-0', state: 'S', ticks: 10),
        3: const ProcThreadStat(name: '1.ui', state: 'S', ticks: 50),
      },
      <int, ProcThreadStat>{
        1: const ProcThreadStat(name: 'DartWorker', state: 'S', ticks: 130),
        2: const ProcThreadStat(name: 'fushi-rwkv-0', state: 'R', ticks: 1010),
        4: const ProcThreadStat(name: 'fushi-rwkv-1', state: 'R', ticks: 900),
        3: const ProcThreadStat(name: '1.ui', state: 'S', ticks: 50),
      },
    );
    expect(out, 'cpu=19.3s[fushi-rwkv-#×2 19.0s R2; DartWorker 0.3s]');
  });

  // BUG-4757（反馈 Z9FwhY9377）：MIUI 熄屏耗电检查说「25 分钟用了 45 分钟 CPU」，而每 30 s 的
  // cpu= 只覆盖最后几个窗口（那时进程已闲）；累计读数回答整段时间里谁在吃 CPU。
  test('cpuSum：进程总数取 /proc/self/stat，分组取活线程累计、按累计排序取前 3', () {
    final Map<int, ProcThreadStat> threads = <int, ProcThreadStat>{
      1: const ProcThreadStat(name: '1.ui', state: 'S', ticks: 1200),
      2: const ProcThreadStat(
        name: 'Chrome_InProcGp',
        state: 'R',
        ticks: 250000,
      ),
      3: const ProcThreadStat(name: 'DartWorker', state: 'S', ticks: 300),
      4: const ProcThreadStat(name: 'DartWorker', state: 'S', ticks: 200),
      5: const ProcThreadStat(name: 'mpv/vo', state: 'S', ticks: 100),
      6: const ProcThreadStat(name: 'idle', state: 'S', ticks: 0),
    };
    expect(
      describeCumulativeCpu(270190, threads),
      'cpuSum=2701.9s[Chrome_InProcGp 2500.0s R1; #.ui 12.0s; DartWorker×2 5.0s; +1]',
    );
    // 读不到 /proc/self/stat：总数退回活线程之和，不含已退出线程，只是下限，标成 ≥。
    expect(
      describeCumulativeCpu(null, threads, top: 1),
      'cpuSum≥2518.0s[Chrome_InProcGp 2500.0s R1; +3]',
    );
    // 没有活线程吃过 CPU：只给进程总数；都没有返回 null。
    expect(
      describeCumulativeCpu(50, const <int, ProcThreadStat>{}),
      'cpuSum=0.5s',
    );
    expect(describeCumulativeCpu(null, const <int, ProcThreadStat>{}), isNull);
  });

  test('线程名归组', () {
    expect(threadGroupOf('fushi-rwkv-12'), 'fushi-rwkv-#');
    expect(threadGroupOf('DartWorker'), 'DartWorker');
  });

  group('maps 分组', () {
    test('匿名映射按名字归组，文件映射不计，secondary 列块大小分布', () {
      const String maps = '''
7000000000-7000100000 rw-p 00000000 00:00 0                              [anon:scudo:secondary]
7000200000-7000300000 rw-p 00000000 00:00 0                              [anon:scudo:secondary]
7000400000-7000c00000 rw-p 00000000 00:00 0                              [anon:scudo:secondary]
7100000000-7110000000 rw-p 00000000 00:00 0                              [anon:scudo:primary]
7200000000-7200400000 rw-p 00000000 00:00 0                              [anon:dart-oldspace]
7300000000-7300001000 r-xp 00000000 fd:01 1234                           /system/lib64/libc.so
7400000000-7400010000 rw-p 00000000 00:00 0
ffffffffff600000-ffffffffff601000 r-xp 00000000 00:00 0                  [vsyscall]
''';
      expect(
        describeMaps(maps),
        'vm=[scudo:primary 256MB/1; scudo:secondary 10.0MB/3; '
        'dart-oldspace 4.0MB/1; anon 64KB/1] sec=[8.0MB×1 1.0MB×2]',
      );
    });

    test('名字里的数字 / 十六进制串折掉，空正文返回 null', () {
      expect(
        mappingGroupOf('[anon:stack_and_tls:12345]', inode: 0),
        'stack_and_tls:#',
      );
      expect(mappingGroupOf('/data/app/x.so', inode: 9), isNull);
      expect(describeMaps(''), isNull);
    });

    test('Issue #6307：nativeMapsProbe 在后台 isolate 解析 maps，结果与同步基线一致', () async {
      final Directory tmp = Directory.systemTemp.createTempSync('maps_probe_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      const String maps = '''
7000000000-7000100000 rw-p 00000000 00:00 0                              [anon:scudo:secondary]
7000200000-7000a00000 rw-p 00000000 00:00 0                              [anon:scudo:secondary]
7100000000-7100400000 rw-p 00000000 00:00 0                              [anon:dart-oldspace]
7300000000-7300001000 r-xp 00000000 fd:01 1234                           /system/lib64/libc.so
''';
      final File mapsFile = File('${tmp.path}/maps')..writeAsStringSync(maps);

      debugDescribeMapsCallsInCurrentIsolate = 0;
      final String? expected = describeMaps(maps);
      expect(expected, isNotNull);
      expect(
        debugDescribeMapsCallsInCurrentIsolate,
        1,
        reason: '前提：在主 isolate 同步调用 describeMaps 必递增主 isolate 计数',
      );

      debugDescribeMapsCallsInCurrentIsolate = 0;
      debugNativeMapsPathOverride = mapsFile.path;
      final String? actual = await nativeMapsProbe();
      expect(actual, expected, reason: '后台 isolate 解析结果必须与同步基线逐字一致');
      expect(
        debugDescribeMapsCallsInCurrentIsolate,
        0,
        reason: 'nativeMapsProbe 不得在主线程 Isolate.current 执行解析',
      );
    });

    test('同类收口：threadCpuProbe 在后台 isolate 读取线程 stat，结果与同步基线一致', () async {
      final Directory tmp = Directory.systemTemp.createTempSync('cpu_probe_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final Directory taskDir = Directory('${tmp.path}/task')..createSync();
      Directory('${taskDir.path}/101').createSync();
      File('${taskDir.path}/101/stat').writeAsStringSync(
        '101 (fushi-rwkv-0) R 1 2 3 4 5 6 7 8 9 10 300 50 0 0 20 0 1 0',
      );
      Directory('${taskDir.path}/102').createSync();
      File('${taskDir.path}/102/stat').writeAsStringSync(
        '102 (DartWorker) S 1 2 3 4 5 6 7 8 9 10 40 10 0 0 20 0 1 0',
      );
      final File procStat = File('${tmp.path}/stat')
        ..writeAsStringSync(
          '100 (fushi) S 1 2 3 4 5 6 7 8 9 10 500 100 0 0 20 0 2 0',
        );

      debugReadProcThreadsCallsInCurrentIsolate = 0;
      final Map<int, ProcThreadStat> syncThreads = readProcThreads(
        taskDirPath: taskDir.path,
      );
      final String? expectedDelta = describeThreadCpuDelta(
        const <int, ProcThreadStat>{},
        syncThreads,
      );
      final String? expectedSum = describeCumulativeCpu(600, syncThreads);
      final String expected = <String?>[
        expectedDelta,
        expectedSum,
      ].whereType<String>().join(' ');
      expect(
        debugReadProcThreadsCallsInCurrentIsolate,
        1,
        reason: '前提：主 isolate 同步调用 readProcThreads 必递增主 isolate 计数',
      );

      debugReadProcThreadsCallsInCurrentIsolate = 0;
      debugProcTaskDirOverride = taskDir.path;
      debugProcStatPathOverride = procStat.path;
      final String? actual = await threadCpuProbe();
      expect(actual, expected, reason: '后台 isolate 读取结果必须与同步基线逐字一致');
      expect(
        debugReadProcThreadsCallsInCurrentIsolate,
        0,
        reason: 'threadCpuProbe 不得在主线程 Isolate.current 同步列读 /proc/self/task',
      );
    });
  });

  test('smaps 按映射组累计 Rss，文件映射按「上级目录/文件名」', () {
    const String smaps = '''
7000000000-7000100000 rw-p 00000000 00:00 0                              [anon:scudo:secondary]
Size:               1024 kB
Rss:                1024 kB
7000200000-7000300000 rw-p 00000000 00:00 0                              [anon:scudo:secondary]
Rss:                 512 kB
7300000000-7300100000 r--s 00000000 fd:01 99                             /data/user/0/app/srs.db
Rss:                2048 kB
7400000000-7400300000 r--s 00000000 fd:01 100                            /data/user/0/app/dicts/jmdict/blobs.bin
Rss:                3072 kB
7500000000-7500100000 r--s 00000000 fd:01 101                            /data/user/0/app/dicts/daijirin/blobs.bin
Rss:                1024 kB
''';
    // 词典各自一个目录、文件名相同：只按文件名归组会把几本词典并成一项，看不出是哪本。
    expect(
      describeSmapsRss(smaps),
      'jmdict/blobs.bin 3.0MB; app/srs.db 2.0MB; scudo:secondary 1.5MB; '
      'daijirin/blobs.bin 1.0MB',
    );
  });

  test('#hw7f_pogDW：malloc 不高、文件映射常驻越档也要 dump，每档只一次', () {
    resetNativeAttributionProbe();
    addTearDown(resetNativeAttributionProbe);
    // 那份报告：malloc=72MB、file=2300MB。
    expect(nativeAttributionDumpTrigger(72, 900), isNull);
    expect(nativeAttributionDumpTrigger(72, 2300), 'file≥1024MB');
    expect(nativeAttributionDumpTrigger(72, 2300), 'file≥2048MB');
    expect(nativeAttributionDumpTrigger(72, 2300), isNull);
    // malloc 越档优先于文件档，且两套档位各记各的。
    expect(nativeAttributionDumpTrigger(900, 2300), 'malloc≥800MB');
    expect(nativeAttributionDumpTrigger(900, null), isNull);
    expect(nativeAttributionDumpTrigger(null, null), isNull);
  });

  test('RssFile 读数：kB → MB，缺行返回 null', () {
    expect(
      parseProcStatusFileRssMb('VmRSS:\t2610176 kB\nRssFile:\t 2355200 kB\n'),
      2300,
    );
    expect(parseProcStatusFileRssMb('VmRSS:\t1 kB\n'), isNull);
    expect(parseProcStatusFileRssMb(null), isNull);
  });
}
