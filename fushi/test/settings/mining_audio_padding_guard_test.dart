import 'dart:io';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/mining_audio_clip.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show AnkiMiningSource;
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show ImmersionMiningRequest;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import '../helpers/prefs_access.dart';

/// 制卡句子音频头/尾 padding 设置（对齐 asbplayer 的 audio padding）守卫。
///
/// 锁住四层契约（不依赖真机 / ffmpeg）：
/// 1. 偏好默认 = 原有声书硬编码常量（头 120 / 尾 200，Never break userspace）+ 写穿
///    Drift + 越界夹到 `0..kMiningPadMaxMs`；
/// 2. [miningSentenceAudioRange] 把偏好值透传给 [padSentenceRange]（默认参数 = 常量，
///    既有调用方签名零变化）；
/// 3. 视频字幕制卡路径用同一个 [padSentenceRange]、喂偏好值、夹锚定 cue 所属流、
///    **先 pad 再 shift**（与有声书链同序）；有声书路径喂偏好值；
/// 4. Anki 设置页有两个滑块行 + 搜索条目，wire 到 AppModel 的 getter/setter，滑块上限与
///    偏好 clamp 共用 [kMiningPadMaxMs]。

FushiDatabase _testDb() {
  return FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
}

AudioCue _cue({required int startMs, required int endMs, String text = 'x'}) {
  return AudioCue()
    ..bookKey = 'book'
    ..chapterHref = 'chapter.xhtml'
    ..sentenceIndex = 0
    ..textFragmentId = '#s0'
    ..text = text
    ..startMs = startMs
    ..endMs = endMs
    ..audioFileIndex = 0;
}

void main() {
  group('偏好层', () {
    late FushiDatabase db;
    late PreferencesRepository repo;

    setUp(() async {
      db = _testDb();
      repo = PreferencesRepository(db);
      await repo.loadFromDb();
    });

    tearDown(() async {
      // 被测的 setter 是 `void ... async` 的 fire-and-forget，调用方 await 不到
      // 它的落盘（本仓 25 个 setter 同模式）。不冲刷就会在 db.close() 之后才落地，
      // 抛 CouldNotRollBackException「database has already been closed」。
      // Drift 的写走串行队列，所以补一次可 await 的写即可把前面全部未决写冲干净
      // ——这比原来那句 50ms 墙钟可靠：忙机上 50ms 不够，闲时又白等。
      await repo.setPref('_drain_pending_writes', 1);
      repo.dispose();
      await db.close();
    });

    test('默认 = 原有声书硬编码常量（头 120 / 尾 200）', () {
      expect(repo.miningAudioHeadPadMs, kMiningHeadPadMs);
      expect(repo.miningAudioTailPadMs, kMiningTailPadMs);
      expect(kMiningHeadPadMs, 120, reason: '默认值改了就是行为变更，必须有意');
      expect(kMiningTailPadMs, 200, reason: '默认值改了就是行为变更，必须有意');
    });

    test('setMiningAudioHeadPadMs 写穿 Drift（往返 + DB key + 越界夹取）', () async {
      // setPref 第一行就写 _prefCache（clamp 在那之前做完），所以同实例 getter
      // 立即可见，不需要等落盘——50ms 墙钟在本机多 agent 并发时是伪红来源。
      repo.setMiningAudioHeadPadMs(300);
      expect(repo.miningAudioHeadPadMs, 300);

      // 跨实例要读 DB，这里才真需要落盘落稳。setter 是 void...async 的
      // fire-and-forget（本仓 25 个 setter 同模式），await 不到；直接走可 await
      // 的 setPref 把值写实，setter 自身的 clamp 语义由下面同实例断言覆盖。
      await repo.setPref('mining_audio_head_pad_ms', 300);
      final PreferencesRepository restored = PreferencesRepository(db);
      await restored.loadFromDb();
      expect(restored.miningAudioHeadPadMs, 300, reason: '设过必须落盘且跨实例可见');
      final Map<String, String> prefs = await db.getAllPrefs();
      expect(
        prefs.containsKey('mining_audio_head_pad_ms'),
        isTrue,
        reason: 'DB key 必须是 mining_audio_head_pad_ms',
      );
      restored.dispose();

      repo.setMiningAudioHeadPadMs(99999);
      expect(repo.miningAudioHeadPadMs, kMiningPadMaxMs, reason: '越界夹到上限');
      repo.setMiningAudioHeadPadMs(-5);
      expect(repo.miningAudioHeadPadMs, 0, reason: '负值夹到 0');
    });

    test('setMiningAudioTailPadMs 写穿 Drift（往返 + DB key + 越界夹取）', () async {
      repo.setMiningAudioTailPadMs(450);
      expect(repo.miningAudioTailPadMs, 450);

      await repo.setPref('mining_audio_tail_pad_ms', 450);
      final PreferencesRepository restored = PreferencesRepository(db);
      await restored.loadFromDb();
      expect(restored.miningAudioTailPadMs, 450, reason: '设过必须落盘且跨实例可见');
      final Map<String, String> prefs = await db.getAllPrefs();
      expect(
        prefs.containsKey('mining_audio_tail_pad_ms'),
        isTrue,
        reason: 'DB key 必须是 mining_audio_tail_pad_ms',
      );
      restored.dispose();

      repo.setMiningAudioTailPadMs(99999);
      expect(repo.miningAudioTailPadMs, kMiningPadMaxMs, reason: '越界夹到上限');
    });
  });

  group('miningSentenceAudioRange 透传 padding', () {
    test('默认参数 = 常量（既有调用方零变化）', () {
      final AudioCue cue = _cue(startMs: 5000, endMs: 6200, text: 'は');
      final AudioPlaybackRange? clip = miningSentenceAudioRange(
        cues: <AudioCue>[cue],
        cue: cue,
        sentence: 'は',
      );
      expect(clip!.startMs, 5000 - kMiningHeadPadMs);
      expect(clip.endMs, 6200 + kMiningTailPadMs);
    });

    test('显式 head/tail 生效，且先 pad 再 shift', () {
      final AudioCue cue = _cue(startMs: 5000, endMs: 6200, text: 'は');
      final AudioPlaybackRange? clip = miningSentenceAudioRange(
        cues: <AudioCue>[cue],
        cue: cue,
        sentence: 'は',
        headPadMs: 0,
        tailPadMs: 700,
        delayMs: -250,
      );
      // pad: 5000/6900；shift -250: 4750/6650。
      expect(clip!.startMs, 4750);
      expect(clip.endMs, 6650);
    });

    test('用户把 tail 调大也不越过下一句（夹边界保留）', () {
      final AudioCue cue = _cue(startMs: 5000, endMs: 6200, text: 'は');
      final AudioCue next = _cue(startMs: 6500, endMs: 8000, text: '次');
      final AudioPlaybackRange? clip = miningSentenceAudioRange(
        cues: <AudioCue>[cue, next],
        cue: cue,
        sentence: 'は',
        tailPadMs: 1000,
      );
      expect(clip!.endMs, 6500, reason: 'tail 被下一句起点夹住');
    });
  });

  group('调用点源码守卫', () {
    test('视频字幕制卡：同一 padSentenceRange、喂偏好、夹锚定 cue 所属流、先 pad 再 shift', () {
      final String src = File(
        'lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
      ).readAsStringSync();
      expect(src, contains('padSentenceRange('));
      expect(src, readsPrefs('miningAudioHeadPadMs', prefix: 'headPadMs: '));
      expect(src, readsPrefs('miningAudioTailPadMs', prefix: 'tailPadMs: '));
      expect(
        src,
        contains('controller.cueStreamOwning(cue)'),
        reason: '夹边界必须用锚定 cue 所属流（主/副字幕独立），不能硬认主流',
      );
      // 先 pad（字幕时基）再 miningClipTimeMs 逆变换：pad 结果必须是 shift 的输入。
      expect(src, contains('miningClipTimeMs(paddedRange?.startMs ?? 0'));
      expect(src, contains('miningClipTimeMs(paddedRange?.endMs ?? 0'));
      expect(
        src,
        isNot(contains('mergedRange?.startMs ?? cue?.startMs')),
        reason: '旧的未 pad 区间不能再直接进 shift',
      );
    });

    test('「字幕起始帧」封面锚点用未 pad 的字幕起点，不跟音频头 padding 往前退', () {
      // 审查 M1：clipStartMs 同时是音频窗起点与 subtitleStart 静态帧取帧时刻；pad 后
      // 封面会抽到字幕开始前那一帧（切镜处 = 上一个镜头）。锚点必须独立成字段。
      final String src = File(
        'lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
      ).readAsStringSync();
      expect(
        src,
        contains('miningClipTimeMs(mergedRange.startMs, clipDelayMs)'),
        reason: '锚点 = 未 pad 的合并区间起点，经同一 A/V 逆变换',
      );
      // BUG-3319：无区间时锚在当前播放位置（播放器轴），不再落 0 抽片头黑帧。
      // b227b01e0e 起「无字幕时间」的句子音频（untimed）先行：锚在查词那一刻的位置。
      expect(
        src.replaceAll(RegExp(r'\s+'), ' '),
        contains(
          'stillFrameAtMs: untimed != null ? untimed.lookupPositionMs '
          ': mergedRange == null ? (controller.positionMs ?? 0)',
        ),
        reason: '无 cue 无草稿时封面锚点 = 当前播放位置',
      );
      expect(
        src,
        contains('stillFrameAtMs: stillFrameAtMs,'),
        reason: '锚点必须真的进 ImmersionMiningRequest',
      );

      final String engine = File(
        'lib/src/mining/immersion_mining_engine.dart',
      ).readAsStringSync();
      // PR #1669（a3452a1c280）起抽取输入可能是播放器缓冲副本（dump-cache），它的 0 点
      // 是播放器轴上的 mediaTimeOffsetMs：封面锚点与音频窗必须按**同一个** offsetMs
      // 换算到输入文件时间轴，锚点本身仍是未 pad 的 stillFrameAnchorMs。
      expect(engine, contains('final int offsetMs = req.mediaTimeOffsetMs;'));
      expect(
        engine,
        contains('final int extractStartMs = req.clipStartMs - offsetMs;'),
        reason: '音频窗起点按 offsetMs 换算到输入时间轴',
      );
      expect(
        engine,
        contains('atSeconds: (req.stillFrameAnchorMs - offsetMs) / 1000.0'),
        reason: '封面锚点 = 未 pad 的锚点，与音频窗同口径减 offsetMs',
      );
      expect(
        engine,
        isNot(contains('atSeconds: req.clipStartMs / 1000.0')),
        reason: '静态帧不能再直接取音频窗起点',
      );
      expect(
        engine,
        isNot(contains('atSeconds: extractStartMs / 1000.0')),
        reason: '静态帧不能取（换算后的）音频窗起点：那含头 padding',
      );
      expect(
        engine,
        isNot(contains('atSeconds: req.stillFrameAnchorMs / 1000.0')),
        reason: '缓冲副本输入下不减 offsetMs 会在错误时刻取帧',
      );
    });

    test('ImmersionMiningRequest.stillFrameAnchorMs：不传回落窗起点、frozen 保留', () {
      ImmersionMiningRequest req({int? still}) => ImmersionMiningRequest(
        fields: const <String, String>{},
        clipStartMs: 4880,
        clipEndMs: 6400,
        stillFrameAtMs: still,
        sentence: 'は',
        source: AnkiMiningSource.video,
      );
      expect(req().stillFrameAnchorMs, 4880, reason: '其它来源不传 = 原行为');
      expect(req(still: 5000).stillFrameAnchorMs, 5000);
      expect(
        req(still: 5000).frozen().stillFrameAnchorMs,
        5000,
        reason: '入队冻结不能丢锚点',
      );
    });

    test('有声书制卡：miningSentenceAudioRange 喂偏好值', () {
      final String src = File(
        'lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
      ).readAsStringSync();
      expect(src, readsPrefs('miningAudioHeadPadMs', prefix: 'headPadMs: '));
      expect(src, readsPrefs('miningAudioTailPadMs', prefix: 'tailPadMs: '));
    });

    test('Anki 设置页：两个滑块行 + 搜索条目，上限与偏好 clamp 共用 kMiningPadMaxMs', () {
      final String page = File(
        'lib/src/pages/implementations/anki_settings_page.dart',
      ).readAsStringSync();
      expect(page, contains("id: 'card_creation.anki.mining_audio_head_pad'"));
      expect(page, contains("id: 'card_creation.anki.mining_audio_tail_pad'"));
      expect(page, readsPrefs('miningAudioHeadPadMs', prefix: 'value: '));
      expect(
        page,
        readsPrefs('setMiningAudioHeadPadMs', prefix: 'onChanged: '),
      );
      expect(page, readsPrefs('miningAudioTailPadMs', prefix: 'value: '));
      expect(
        page,
        readsPrefs('setMiningAudioTailPadMs', prefix: 'onChanged: '),
      );
      expect(page, contains('max: kMiningPadMaxMs.toDouble()'));

      final String schema = File(
        'lib/src/settings/settings_schema_card_creation.dart',
      ).readAsStringSync();
      expect(
        schema,
        contains("id: 'card_creation.anki.mining_audio_head_pad'"),
      );
      expect(
        schema,
        contains("id: 'card_creation.anki.mining_audio_tail_pad'"),
      );

      final String prefs = File(
        'lib/src/models/preferences_repository.dart',
      ).readAsStringSync();
      expect(
        prefs,
        contains('.clamp(0, kMiningPadMaxMs)'),
        reason: '偏好 clamp 与滑块上限必须是同一个常量',
      );
    });
  });
}
