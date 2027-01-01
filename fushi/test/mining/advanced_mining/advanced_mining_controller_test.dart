import 'dart:async';
import 'dart:io' show SocketException;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/media/range_playback.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_controller.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioPlaybackRange;
import 'package:fushi_engine/mining/immersion_mining_request.dart'
    show VideoMiningImageMode;
import 'package:fushi_engine/model_assets/model_asset_manager.dart'
    show ModelAssetCancelled;

import 'advanced_mining_test_host.dart';

/// 「高级制卡」的选择 → 覆盖项（[MiningRequestOverrides]）编码，以及句子 / 音频的
/// 宿主往返。对话框只是这份状态的投影，产出什么由这里一处决定。
void main() {
  late FakeAdvancedMiningHost host;

  setUp(() => host = FakeAdvancedMiningHost());

  Future<AdvancedMiningController> loaded(AdvancedMiningController c) async {
    await c.load();
    return c;
  }

  test('提交同步冻结选择，销毁输入控制器和改变下一次选择不影响请求', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(
        host.capabilities(
          deck: host.deck(),
          sentence: host.sentence(),
          audio: host.audio(),
          wordAudio: host.wordAudio(),
          fields: const AdvancedMiningFieldsSection(
            fields: [
              AdvancedMiningField(name: 'Extra', template: '{sentence}'),
            ],
            visibleFields: {'Extra'},
          ),
        ),
      ),
    );
    c.startEdit(SentenceContextSlot.prev, 0, c.prev.first);
    c.editController!.text = '前の文';
    await c.commitEdit();
    c.selectDeck('日语::听力');
    c.selectWordAudio(1);
    c.nudgeAudioEdge(start: false, deltaMs: 250);
    c.fieldController('Extra').text = 'edited';
    final Future<bool> pending = c.submit();
    expect(c.submit, throwsStateError);
    c.selectDeck('日语::动画');
    c.nudgeAudioEdge(start: false, deltaMs: 250);
    c.dispose();
    expect(await pending, isTrue);
    expect(host.confirms.single.deckName, '日语::听力');
    expect(host.confirms.single.audioEndDeltaMs, 250);
    expect(host.confirms.single.fieldValues, {'Extra': 'edited'});
    expect(host.confirmWordAudioUrls.single, contains('https://audio.test/'));
    expect(host.edits['prev0'], '前の文');
  });

  test('窗口销毁后仍使用这一张的漫画页与自定义裁框', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(host.mangaPage()),
    );
    c.setCropRect(const Rect.fromLTRB(0.1, 0.1, 0.5, 0.5));
    final Future<bool> submitted = c.submit();
    c.dispose();
    expect(await submitted, isTrue);
    final MiningImageCrop crop = host.confirms.single.crop!;
    expect(crop.pageIndex, 46);
    expect(crop.left, closeTo(0.1, 1e-9));
    expect(crop.right, closeTo(0.5, 1e-9));
  });

  test('提交前取消会释放下次开窗，不进入后台制卡', () async {
    final AdvancedMiningSubmission handoff = AdvancedMiningSubmission(
      () => true,
    );
    await handoff.releaseAfterDismissal();
    await handoff.readyForNextDialog;
    expect(handoff.detached, isFalse);
  });

  test('视频回点已返回仍要等引擎接管媒体才能释放', () async {
    final AdvancedMiningSubmission handoff = AdvancedMiningSubmission(
      () => true,
    );
    handoff.begin(const MiningRequestOverrides());
    handoff.reserveMedia();
    handoff.roundTripEnded();
    bool released = false;
    final Future<void> release = handoff.releaseAfterDismissal().then<void>((
      _,
    ) {
      released = true;
    });
    await pumpEventQueue();
    expect(released, isFalse);
    handoff.captured();
    await release;
    expect(released, isTrue);
  });

  group('提交后先关窗：句子调整只归这一笔', () {
    late MiningSentenceDraft draft;
    late bool current;
    late AdvancedMiningSubmission handoff;

    void pick(String sentence) => draft.setContext(
      prev: <MiningDraftSentence>[MiningDraftSentence(sentence: sentence)],
    );

    // 弹窗里原本选了「甲」，窗口里换成「乙」并改了当前句，提交后手动关窗。
    Future<void> submitAndDismiss() async {
      pick('甲');
      handoff.holdDraft(draft);
      pick('乙');
      draft.editSentence(
        slot: SentenceContextSlot.current,
        index: 0,
        text: '改过',
      );
      handoff.begin(const MiningRequestOverrides());
      handoff.captured();
      await handoff.releaseAfterDismissal();
    }

    setUp(() {
      draft = MiningSentenceDraft();
      current = true;
      handoff = AdvancedMiningSubmission(() => current);
    });

    test('卡还在写时草稿已回到开窗前，下一张不带这一笔的前后文和手改', () async {
      await submitAndDismiss();
      expect(draft.composeText('句'), '甲\n句');
      expect(draft.hasEdits, isFalse);
      handoff.settled(landed: true);
      expect(draft.composeText('句'), '甲\n句');
    });

    test('没制成：调整还回来，重开能接着制', () async {
      await submitAndDismiss();
      handoff.settled(landed: false);
      expect(draft.composeText('句'), '乙\n改过');
    });

    test('没制成但草稿已被动过，或又开了窗：不盖掉新的', () async {
      await submitAndDismiss();
      pick('丙');
      handoff.settled(landed: false);
      expect(draft.composeText('句'), '丙\n句');

      handoff = AdvancedMiningSubmission(() => current);
      await submitAndDismiss();
      current = false;
      handoff.settled(landed: false);
      expect(draft.composeText('句'), '甲\n句');
    });

    test('关窗前已有结局：不动草稿', () async {
      pick('甲');
      handoff.holdDraft(draft);
      pick('乙');
      handoff.begin(const MiningRequestOverrides());
      handoff.captured();
      handoff.settled(landed: false);
      await handoff.releaseAfterDismissal();
      expect(draft.composeText('句'), '乙\n句');
    });
  });

  group('锁定上下文与后台制卡', () {
    const AudioPlaybackRange lookupA = AudioPlaybackRange(
      audioFileIndex: 0,
      startMs: 2000,
      endMs: 2900,
    );
    late MiningSentenceDraft draft;
    late String lookup;
    late bool current;

    // 宿主的取句：锁着用锁住的那一段，否则用此刻查的那句。
    AdvancedMiningSubmission open() {
      current = true;
      return AdvancedMiningSubmission(
        () => current,
        capture: (MiningRequestOverrides _) => draft.composeText(lookup),
      )..holdDraft(draft);
    }

    Future<void> submitAndDismiss(AdvancedMiningSubmission handoff) async {
      handoff.begin(const MiningRequestOverrides());
      handoff.captured();
      await handoff.releaseAfterDismissal();
    }

    // 窗口里选好前文、锁定，提交后手动关窗。
    Future<AdvancedMiningSubmission> submitLocked() async {
      final AdvancedMiningSubmission handoff = open();
      draft
        ..setContext(
          prev: const <MiningDraftSentence>[
            MiningDraftSentence(sentence: '甲。'),
          ],
        )
        ..lock(MiningDraftSentence(sentence: lookup, audioRange: lookupA));
      await submitAndDismiss(handoff);
      return handoff;
    }

    setUp(() {
      draft = MiningSentenceDraft();
      lookup = '乙。';
    });

    test('锁着提交、关窗、立刻解锁再查新词：第一张仍是锁住的那段', () async {
      final AdvancedMiningSubmission first = await submitLocked();
      draft.unlock();
      // 查新词：旧的提交不再拥有草稿，宿主清空后从新句起步。
      current = false;
      final bool Function() firstOwns = first.isCurrent;
      lookup = '丙。';
      draft.clear();
      expect(firstOwns(), isFalse);
      final AdvancedMiningSubmission second = open();
      await submitAndDismiss(second);
      first.settled(landed: true);

      expect(first.inputs, '甲。\n乙。');
      expect(second.inputs, '丙。');
    });

    test('提交后才锁定别的句子：第一张不受影响', () async {
      final AdvancedMiningSubmission first = open();
      await submitAndDismiss(first);
      lookup = '丙。';
      draft.lock(MiningDraftSentence(sentence: lookup));
      expect(first.inputs, '乙。');
      expect(draft.composeText('丁。'), '丙。');
    });

    test('锁着提交并关窗：锁住的那段留给后面的词，解锁后不再带着它', () async {
      final AdvancedMiningSubmission first = await submitLocked();
      expect(draft.isLocked, isTrue);
      expect(draft.composeText('丙。'), '甲。\n乙。');
      first.settled(landed: true);
      expect(draft.composeText('丙。'), '甲。\n乙。');
      draft.unlock();
      expect(draft.composeText('丙。'), '丙。');
    });

    test('锁着提交没制成：重开解锁后选好的前文还在', () async {
      final AdvancedMiningSubmission first = await submitLocked();
      first.settled(landed: false);
      draft.unlock();
      expect(draft.composeText('乙。'), '甲。\n乙。');
    });

    test('没制成前已经解锁：不把锁过的那段塞回来', () async {
      final AdvancedMiningSubmission first = await submitLocked();
      draft.unlock();
      first.settled(landed: false);
      expect(draft.composeText('乙。'), '乙。');
    });

    test('开窗时锁着更早查词的那段，窗口里解锁再提交：关窗后不把它换回来', () async {
      draft
        ..setContext(
          prev: const <MiningDraftSentence>[
            MiningDraftSentence(sentence: '旧。'),
          ],
        )
        ..lock(const MiningDraftSentence(sentence: '旧句。'))
        ..clear();
      final AdvancedMiningSubmission handoff = open();
      draft.unlock();
      await submitAndDismiss(handoff);
      expect(handoff.inputs, '乙。');
      expect(draft.composeText('乙。'), '乙。');
    });
  });

  test('什么都不动：覆盖项为空，与一键「+」等价', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(host.videoPage()),
    );
    expect(c.buildOverrides().isEmpty, isTrue);
  });

  test('卡组：只有与默认不同时才写，选回默认就不写', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(host.videoPage()),
    );
    c.selectDeck('日语::动画');
    expect(c.buildOverrides().deckName, '日语::动画');
    c.selectDeck('日语::挖矿');
    expect(c.buildOverrides().deckName, isNull);
  });

  test('没有默认卡组时预选第一个，并如实写进覆盖项', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(
        host.capabilities(deck: host.deck(defaultDeck: null)),
      ),
    );
    expect(c.deckName, '日语::挖矿');
    expect(c.buildOverrides().deckName, '日语::挖矿');
  });

  test('音频起止偏移：每次微调都重新 describe，偏移进覆盖项', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(host.videoPage()),
    );
    c.nudgeAudioEdge(start: false, deltaMs: 250);
    c.nudgeAudioEdge(start: true, deltaMs: -250);
    await pumpEventQueue();
    expect(host.describeCalls.last, <int>[-250, 250]);
    final MiningRequestOverrides o = c.buildOverrides();
    expect(o.audioStartDeltaMs, -250);
    expect(o.audioEndDeltaMs, 250);
    expect(
      c.audioWindow!.startMs,
      FakeAdvancedMiningHost.sentenceStartMs - 250,
    );
  });

  test('不要音频：视频片段不可选，已选片段时退回动图', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(
        host.videoPage(defaultMode: VideoMiningImageMode.videoClip),
      ),
    );
    expect(c.videoImageMode, VideoMiningImageMode.videoClip);
    c.setOmitAudio(true);
    expect(c.isImageModeEnabled(VideoMiningImageMode.videoClip), isFalse);
    expect(c.videoImageMode, VideoMiningImageMode.gif);
    c.selectVideoImageMode(VideoMiningImageMode.videoClip);
    expect(c.videoImageMode, VideoMiningImageMode.gif, reason: '禁用的方式点不上');
    final MiningRequestOverrides o = c.buildOverrides();
    expect(o.omitAudio, isTrue);
    expect(o.videoImageMode, VideoMiningImageMode.gif.wireName);
  });

  test('动图首尾帧逐帧挪动 = 挪同一对音频偏移（步长 frameStepMs）', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(host.videoPage()),
    );
    c.nudgeVideoEdge(first: true, forward: true);
    c.nudgeVideoEdge(first: false, forward: false);
    final MiningRequestOverrides o = c.buildOverrides();
    expect(o.audioStartDeltaMs, 42);
    expect(o.audioEndDeltaMs, -42);
    expect(o.videoImageMode, isNull, reason: '方式没变');
  });

  test('静态帧：挪过才写 coverFrameAtMs；切方式写 wireName', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(host.videoPage()),
    );
    c.selectVideoImageMode(VideoMiningImageMode.currentFrame);
    expect(c.buildOverrides().coverFrameAtMs, isNull);
    expect(
      c.buildOverrides().videoImageMode,
      VideoMiningImageMode.currentFrame.wireName,
    );
    c.nudgeStillFrame(forward: true);
    c.nudgeStillFrame(forward: true);
    expect(c.buildOverrides().coverFrameAtMs, 725000 + 84);
    c.nudgeStillFrame(forward: false);
    c.nudgeStillFrame(forward: false);
    expect(c.buildOverrides().coverFrameAtMs, isNull, reason: '挪回原处 = 没挪');
  });

  test('图片选「不要」→ omitImage', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(host.videoPage()),
    );
    c.selectVideoImageMode(null);
    final MiningRequestOverrides o = c.buildOverrides();
    expect(o.omitImage, isTrue);
    expect(o.videoImageMode, isNull);
  });

  test('基准时刻不可用的静态方式不出现', () async {
    final AdvancedMiningController c = await loaded(
      AdvancedMiningController(
        host.capabilities(
          // 没有查词瞬间那一帧的视频来源（例如远端流）。
          video: const AdvancedMiningVideoImageSection(
            modes: VideoMiningImageMode.values,
            defaultMode: VideoMiningImageMode.gif,
            subtitleStartMs: 1000,
          ),
        ),
      ),
    );
    expect(
      c.availableImageModes,
      isNot(contains(VideoMiningImageMode.currentFrame)),
    );
  });

  group('网页视频：只能要 / 不要（反馈 riEwJuzcZl）', () {
    AdvancedMiningCapabilities web({MiningRequestOverrides? preset}) =>
        AdvancedMiningCapabilities(
          matched: '草',
          deck: host.deck(),
          sections: AdvancedMiningSections(
            sentence: host.sentence(),
            audio: const AdvancedMiningAudioSection.keepOrOmit(),
            videoImage: const AdvancedMiningVideoImageSection.modesOnly(
              modes: <VideoMiningImageMode>[
                VideoMiningImageMode.gif,
                VideoMiningImageMode.currentFrame,
              ],
              defaultMode: VideoMiningImageMode.currentFrame,
            ),
          ),
          preset: preset,
          onConfirm: (MiningRequestOverrides _, {String? wordAudioUrl}) async =>
              true,
        );

    test('没有帧时刻也能选静态方式；不动 = 一键「+」', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(web()),
      );
      expect(c.videoImageMode, VideoMiningImageMode.currentFrame);
      expect(c.buildOverrides().isEmpty, isTrue);
    });

    test('去掉音频和图片 → omitAudio + omitImage', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(web()),
      );
      c.setOmitAudio(true);
      c.selectVideoImageMode(null);
      final MiningRequestOverrides o = c.buildOverrides();
      expect(o.omitAudio, isTrue);
      expect(o.omitImage, isTrue);
    });

    test('从方案按钮进来：方案是默认值，没改的项原样带回，改了的以对话框为准', () async {
      const MiningRequestOverrides preset = MiningRequestOverrides(
        omitAudio: true,
        omitImage: true,
        noteTypeName: 'Sentence',
        fieldTemplates: <String, String>{'Expression': '{reading}'},
      );
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(web(preset: preset)),
      );
      expect(c.omitAudio, isTrue);
      expect(c.videoImageMode, isNull);
      expect(c.buildOverrides().toJson(), preset.toJson());

      c.setOmitAudio(false);
      c.selectVideoImageMode(VideoMiningImageMode.gif);
      final MiningRequestOverrides o = c.buildOverrides();
      expect(o.omitAudio, isFalse);
      expect(o.omitImage, isFalse);
      expect(o.videoImageMode, VideoMiningImageMode.gif.wireName);
      expect(o.noteTypeName, 'Sentence');

      await c.resetToDefaults();
      expect(c.buildOverrides().toJson(), preset.toJson());
    });

    test('页面没给的分区：方案的「不要」照旧生效', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(
          AdvancedMiningCapabilities(
            matched: '草',
            sections: AdvancedMiningSections.none,
            preset: const MiningRequestOverrides(
              deckName: 'D',
              omitAudio: true,
              omitImage: true,
            ),
            onConfirm:
                (MiningRequestOverrides _, {String? wordAudioUrl}) async =>
                    true,
          ),
        ),
      );
      final MiningRequestOverrides o = c.buildOverrides();
      expect((o.deckName, o.omitAudio, o.omitImage), ('D', true, true));
    });
  });

  group('漫画裁切', () {
    test('模型可用：默认所在分镜，确认带 crop + 页号', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.mangaPage()),
      );
      expect(c.cropChoice, MangaCropChoice.panel);
      final MiningImageCrop crop = c.buildOverrides().crop!;
      expect(crop.pageIndex, 46);
      expect(crop.left, closeTo(0.51, 1e-9));
      expect(crop.bottom, closeTo(0.67, 1e-9));
    });

    test('整页也带 crop（0,0,1,1）：用户明确不裁，压过默认裁分镜设置', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.mangaPage()),
      );
      c.selectCropChoice(MangaCropChoice.wholePage);
      final MiningRequestOverrides o = c.buildOverrides();
      expect(o.isEmpty, isFalse);
      expect(o.crop!.isWholePage, isTrue);
    });

    test('无模型：默认文字周围；「不要」→ omitImage 不带 crop', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.mangaPage(modelAvailable: false)),
      );
      expect(c.cropChoice, MangaCropChoice.textArea);
      c.selectCropChoice(MangaCropChoice.none);
      final MiningRequestOverrides o = c.buildOverrides();
      expect(o.omitImage, isTrue);
      expect(o.crop, isNull);
    });

    test('预选建议算不出来时，自己框的范围照样带进卡片（反馈 aYZU5t3gm2）', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.mangaPage(suggestions: null)),
      );
      expect(c.cropChoice, MangaCropChoice.wholePage);
      c.setCropRect(const Rect.fromLTRB(0.1, 0.2, 0.5, 0.6));
      final MiningImageCrop crop = c.buildOverrides().crop!;
      expect(crop.pageIndex, 46);
      expect(crop.left, closeTo(0.1, 1e-9));
      expect(crop.bottom, closeTo(0.6, 1e-9));
    });

    test('在图上动框 → 自定义；Tab 切到所在分镜 → 记成所在分镜', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.mangaPage()),
      );
      c.setCropRect(const Rect.fromLTRB(0.1, 0.1, 0.5, 0.5));
      expect(c.cropChoice, MangaCropChoice.custom);
      expect(c.buildOverrides().crop!.right, closeTo(0.5, 1e-9));
      c.setCropRect(
        FakeAdvancedMiningHost.mangaSuggestions.containingPanel!,
        fromPanelCycle: true,
      );
      expect(c.cropChoice, MangaCropChoice.panel);
      c.setCropRect(
        FakeAdvancedMiningHost.mangaSuggestions.panels.first,
        fromPanelCycle: true,
      );
      expect(c.cropChoice, MangaCropChoice.custom);
    });

    test('下载模型：完成后重拿建议并切到所在分镜', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.mangaPage(modelAvailable: false)),
      );
      final Future<PanelModelDownloadOutcome> done = c.downloadPanelModel();
      await pumpEventQueue();
      host.downloadController!.add(4000000);
      await pumpEventQueue();
      expect(c.downloadedBytes, 4000000);
      await host.downloadController!.close();
      expect(await done, PanelModelDownloadOutcome.installed);
      expect(c.panelModelAvailable, isTrue);
      expect(host.suggestionLoads.length, 2);
      expect(c.cropChoice, MangaCropChoice.panel);
    });

    test('下载模型：别处取消了这次安装 → 算取消，不算失败', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.mangaPage(modelAvailable: false)),
      );
      final Future<PanelModelDownloadOutcome> done = c.downloadPanelModel();
      await pumpEventQueue();
      host.downloadController!.addError(
        const ModelAssetCancelled('manga-panel'),
      );
      expect(await done, PanelModelDownloadOutcome.cancelled);
      expect(c.downloadedBytes, isNull);
      expect(c.panelModelAvailable, isFalse);
    });

    test('下载模型：真失败 → failed', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.mangaPage(modelAvailable: false)),
      );
      final Future<PanelModelDownloadOutcome> done = c.downloadPanelModel();
      await pumpEventQueue();
      host.downloadController!.addError(const SocketException('offline'));
      expect(await done, PanelModelDownloadOutcome.failed);
      expect(c.panelModelAvailable, isFalse);
    });

    test('下载模型：已在下载时再点 → notStarted，不当失败，原下载照常', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.mangaPage(modelAvailable: false)),
      );
      final Future<PanelModelDownloadOutcome> first = c.downloadPanelModel();
      await pumpEventQueue();
      expect(
        await c.downloadPanelModel(),
        PanelModelDownloadOutcome.notStarted,
      );
      expect(c.downloadingPanelModel, isTrue);
      await host.downloadController!.close();
      expect(await first, PanelModelDownloadOutcome.installed);
    });

    test('下载模型：这一页没有下载入口 → notStarted', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(
          host.capabilities(
            deck: host.deck(),
            sentence: host.sentence(),
            manga: host.manga(modelAvailable: false, downloadable: false),
          ),
        ),
      );
      expect(
        await c.downloadPanelModel(),
        PanelModelDownloadOutcome.notStarted,
      );
      expect(c.downloadedBytes, isNull);
    });
  });

  group('句子', () {
    test('× 最外侧前文 = 句数减一；中间句 = 移除', () async {
      host.prevCount = 2;
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      await c.dismissSentence(SentenceContextSlot.prev, 1);
      expect(host.removeCalls.single, <Object>[
        SentenceContextSlot.prev,
        1,
        true,
      ]);
      expect(c.prevRemoved, <bool>[false, true]);
      await c.dismissSentence(SentenceContextSlot.prev, 0);
      expect(host.setContextCalls.last, <int>[1, 1]);
    });

    test('「恢复默认」：上下文回到打开时的快照，选择全部归位', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      await c.adjustContext(prevDir: true, plus: true);
      c.selectDeck('日语::听力');
      c.nudgeAudioEdge(start: true, deltaMs: 250);
      c.selectVideoImageMode(VideoMiningImageMode.subtitleStart);
      expect(c.buildOverrides().isEmpty, isFalse);
      await c.resetToDefaults();
      expect(host.setContextCalls.last, <int>[1, 1]);
      expect(c.prev.length, 1);
      expect(c.buildOverrides().isEmpty, isTrue);
    });

    // 反馈 _RLnsVq_QZ：清空前文 / 后文 = 只去文字、保留音频，不再转成移除。
    test('清空前文确认 = 写入空文本（不移除），并重新描述音频区间', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      c.startEdit(SentenceContextSlot.prev, 0, c.prev[0]);
      c.editController!.text = '';
      final int describedBefore = host.describeCalls.length;
      await c.commitEdit();
      for (int i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(host.editCalls, <List<Object>>[
        <Object>[SentenceContextSlot.prev, 0, ''],
      ]);
      expect(host.removeCalls, isEmpty);
      expect(c.prev, <String>['']);
      expect(c.prevRemoved, <bool>[false]);
      expect(host.describeCalls.length, greaterThan(describedBefore));
    });

    test('「恢复原文」把宿主原句写回输入框（不自动提交）', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      host.edits['next0'] = '';
      await c.refreshSentences();
      expect(c.originalOf(SentenceContextSlot.next, 0), 'あと0。');
      c.startEdit(SentenceContextSlot.next, 0, c.next[0]);
      expect(c.editController!.text, '');
      c.restoreEditToOriginal();
      expect(c.editController!.text, 'あと0。');
      expect(c.editController!.selection.baseOffset, 'あと0。'.length);
      expect(c.editing, isTrue);
      expect(host.editCalls, isEmpty);
    });

    test('旧宿主不给原句：originalOf 返回 null；当前句与越界也是 null', () async {
      host.sendOriginals = false;
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      expect(c.originalOf(SentenceContextSlot.prev, 0), isNull);
      expect(c.clearKeepsAudio, isFalse);
      host.sendOriginals = true;
      await c.refreshSentences();
      expect(c.clearKeepsAudio, isTrue);
      expect(c.originalOf(SentenceContextSlot.prev, 0), 'まえ0。');
      expect(c.originalOf(SentenceContextSlot.current, 0), isNull);
      expect(c.originalOf(SentenceContextSlot.prev, 5), isNull);
    });

    test('加到封顶：宿主不再给更多句时禁用「加一句」', () async {
      final FakeAdvancedMiningHost capped = FakeAdvancedMiningHost(maxPrev: 1);
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(capped.videoPage()),
      );
      await c.adjustContext(prevDir: true, plus: true);
      expect(c.prevAtMax, isTrue);
    });
  });
  group('打码', () {
    const MiningMosaicRegion a = MiningMosaicRegion(
      left: 0.1,
      top: 0.1,
      right: 0.4,
      bottom: 0.3,
    );
    const MiningMosaicRegion b = MiningMosaicRegion(
      left: 0.5,
      top: 0.5,
      right: 0.9,
      bottom: 0.8,
    );

    test('视频：静态方式对着那一帧；动图 / 片段也能打码（降级为字幕开头静帧并提示）', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      c.selectVideoImageMode(VideoMiningImageMode.subtitleStart);
      expect(c.mosaicApplicable, isTrue);
      expect(c.mosaicForcesStill, isFalse);
      expect(c.mosaicFrameMs, 724100);
      c.nudgeStillFrame(forward: true);
      expect(c.mosaicFrameMs, 724100 + 42, reason: '挪了帧就对着新那一帧');
      c.setMosaicRegions(<MiningMosaicRegion>[a, b]);
      expect(c.buildOverrides().mosaic, <MiningMosaicRegion>[a, b]);

      c.selectVideoImageMode(VideoMiningImageMode.gif);
      expect(c.mosaicApplicable, isTrue);
      expect(c.mosaicForcesStill, isTrue);
      expect(c.mosaicFrameMs, 724100, reason: '降级后出的是字幕开头那一帧');
      final MiningRequestOverrides gif = c.buildOverrides();
      expect(gif.mosaic, <MiningMosaicRegion>[a, b]);
      expect(gif.videoImageMode, isNull, reason: '方式没改，降级由宿主按打码判');

      c.selectVideoImageMode(VideoMiningImageMode.currentFrame);
      expect(c.mosaicForcesStill, isFalse);
      expect(c.mosaicFrameMs, 725000);

      c.selectVideoImageMode(null);
      final MiningRequestOverrides none = c.buildOverrides();
      expect(none.omitImage, isTrue);
      expect(none.mosaic, isEmpty, reason: '不要图片时不带码');
    });

    test('视频：取不到帧的来源不能打码', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(
          host.capabilities(
            video: host.video(
              defaultMode: VideoMiningImageMode.currentFrame,
              withFrames: false,
            ),
          ),
        ),
      );
      c.setMosaicRegions(<MiningMosaicRegion>[a]);
      expect(c.mosaicApplicable, isFalse);
      expect(c.buildOverrides().mosaic, isEmpty);
    });

    test('漫画：与裁切共存（码相对整页，不随取景框变）；「不要」时不带', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.mangaPage()),
      );
      c.setMosaicRegions(<MiningMosaicRegion>[a]);
      MiningRequestOverrides o = c.buildOverrides();
      expect(o.crop!.pageIndex, 46);
      expect(o.mosaic, <MiningMosaicRegion>[a]);
      c.setCropRect(const Rect.fromLTRB(0.2, 0.2, 0.6, 0.6));
      o = c.buildOverrides();
      expect(o.mosaic, <MiningMosaicRegion>[a], reason: '换取景框不改打码坐标');
      c.selectCropChoice(MangaCropChoice.none);
      o = c.buildOverrides();
      expect(o.omitImage, isTrue);
      expect(o.mosaic, isEmpty);
    });

    test('静态截图分区：截图到手才能打码；清除 / 恢复默认清空', () async {
      final Uint8List png = Uint8List.fromList(<int>[1, 2, 3]);
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(
          host.capabilities(
            deck: host.deck(),
            still: AdvancedMiningStillImageSection(
              loadImage: () async => png,
              mosaicForcesStill: true,
            ),
          ),
        ),
      );
      expect(c.stillImageBytes, same(png));
      expect(c.mosaicApplicable, isTrue);
      expect(c.buildOverrides().isEmpty, isTrue, reason: '没打码 = 一键「+」');
      c.setMosaicRegions(<MiningMosaicRegion>[a, b]);
      expect(c.buildOverrides().mosaic, hasLength(2));
      c.clearMosaic();
      expect(c.buildOverrides().isEmpty, isTrue);
      c.setMosaicRegions(<MiningMosaicRegion>[b]);
      await c.resetToDefaults();
      expect(c.mosaicRegions, isEmpty);
    });

    test('静态截图分区：抓不到图时不能打码', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(
          host.capabilities(
            still: AdvancedMiningStillImageSection(loadImage: () async => null),
          ),
        ),
      );
      expect(c.stillImageBytes, isNull);
      expect(c.stillImageLoading, isFalse);
      c.setMosaicRegions(<MiningMosaicRegion>[a]);
      expect(c.buildOverrides().mosaic, isEmpty);
    });
  });

  // BUG-3814 / FDN66-xurt：试听播完后按钮停在「停止」，下一次点击只是去停一段早已
  // 结束的播放，要点两次才能再听。按钮必须跟宿主交回的句柄走。
  group('试听按钮跟着那段播放的结局走', () {
    test('拖动试听不修改制卡边界，播放途中松手从新位置试听', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      c.setPreviewOffset(-1);
      expect(c.previewOffsetMs, 0);
      await c.togglePreview();
      await c.seekPreview(999999);
      expect(c.previewOffsetMs, greaterThan(0));
      expect(host.previewCalls.last, <int>[c.previewLimitMs, 0]);
      expect(c.audioStartDeltaMs, 0);
      expect(c.audioEndDeltaMs, 0);
      expect(c.buildOverrides().isEmpty, isTrue);
      await c.stopPreview();
    });

    test('播完自动复位；下一次点击是重新试听而不是停止', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      expect(await c.togglePreview(), isTrue);
      expect(c.previewing, isTrue);

      host.playbacks.single.finish(RangePlaybackEnd.reachedEnd);
      await pumpEventQueue();
      expect(c.previewing, isFalse, reason: '这段播完了，按钮回到「试听」');

      // 改了句子间隔（偏移）后再听：一次点击就是重新起播。
      c.nudgeAudioEdge(start: false, deltaMs: 250);
      await pumpEventQueue();
      expect(await c.togglePreview(), isTrue);
      expect(host.previewCalls, hasLength(2));
      expect(host.previewCalls.last, <int>[0, 250]);
      expect(host.stopCalls, 0, reason: '第二次点击不能被当成「停止」吃掉');
      expect(c.previewing, isTrue);
    });

    test('宿主播完才返回（有声书片段播放器）：返回时按钮即复位', () async {
      host.previewEndsBeforeReturn = true;
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      expect(await c.togglePreview(), isTrue);
      await pumpEventQueue();
      expect(c.previewing, isFalse);
    });

    test('被宿主侧打断（seek / 换片）同样复位', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      await c.togglePreview();
      host.playbacks.single.finish(RangePlaybackEnd.interrupted);
      await pumpEventQueue();
      expect(c.previewing, isFalse);
    });

    test('停掉的旧一段晚到的结局不复位新一段', () async {
      // 这个宿主停止时不立刻收尾旧句柄，模拟「旧一段的结束晚于新一段起播才到」。
      final List<RangePlayback> started = <RangePlayback>[];
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(
          host.capabilities(
            audio: AdvancedMiningAudioSection(
              describe: (int s, int e) async =>
                  const AdvancedMiningAudioWindow(startMs: 0, endMs: 1000),
              preview: (int s, int e) async {
                final RangePlayback p = RangePlayback();
                started.add(p);
                return p;
              },
              stopPreview: () async {},
            ),
          ),
        ),
      );
      await c.togglePreview();
      await c.togglePreview(); // 停
      expect(c.previewing, isFalse);
      await c.togglePreview(); // 新一段
      expect(c.previewing, isTrue);
      started.first.finish(RangePlaybackEnd.interrupted);
      await pumpEventQueue();
      expect(c.previewing, isTrue, reason: '旧一段的结局不归新一段管');
      started.last.finish(RangePlaybackEnd.reachedEnd);
      await pumpEventQueue();
      expect(c.previewing, isFalse);
    });

    test('起播途中点了停止：起播落地后补停，按钮保持「试听」', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      host.previewGate = Completer<void>();
      final Future<bool> starting = c.togglePreview();
      await pumpEventQueue();
      expect(c.previewing, isTrue);
      await c.togglePreview(); // 停（起播还在途）
      expect(c.previewing, isFalse);
      expect(host.stopCalls, 1);
      host.previewGate!.complete();
      expect(await starting, isTrue);
      await pumpEventQueue();
      expect(host.stopCalls, 2, reason: '停止早于起播落地：宿主随后放出来的那段要补停');
      expect(c.previewing, isFalse);
    });

    test('没有可试听的音频：如实返回 false，按钮复位', () async {
      host.previewResult = false;
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      expect(await c.togglePreview(), isFalse);
      expect(c.previewing, isFalse);
    });
  });

  // 反馈 66LR2RsYcl：区间条端点可拖、Shift / Ctrl 换步长。约束与换档都在控制器 /
  // 纯函数一处，按钮、方向键、拖动三条路径共用。
  group('端点拖动与修饰键步长', () {
    const int start0 = FakeAdvancedMiningHost.sentenceStartMs;
    // 默认 3 句：区间 = [start0, start0 + 3000]。

    test('setAudioEdgeDelta 设绝对偏移；live（describe: false）不问宿主', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      final int before = host.describeCalls.length;
      c.setAudioEdgeDelta(start: true, deltaMs: 300, describe: false);
      c.setAudioEdgeDelta(start: true, deltaMs: 420, describe: false);
      await pumpEventQueue();
      expect(host.describeCalls.length, before, reason: '拖动途中不逐帧问宿主');
      expect(c.audioStartDeltaMs, 420);
      expect(c.audioWindow!.startMs, start0 + 420, reason: '乐观更新跟手');
      await c.refreshAudioWindow();
      expect(host.describeCalls.last, <int>[420, 0]);
      expect(c.buildOverrides().audioStartDeltaMs, 420);
    });

    test('起点拖过终点：夹到「终点 - 最短时长」，区间不倒挂', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      c.setAudioEdgeDelta(start: true, deltaMs: 99999);
      await pumpEventQueue();
      expect(c.audioStartDeltaMs, 3000 - kAdvancedMiningAudioMinDurationMs);
      expect(c.audioWindow!.durationMs, kAdvancedMiningAudioMinDurationMs);
    });

    test('终点拖过起点 / 按钮一路往前：同样夹到最短时长', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      for (int i = 0; i < 20; i++) {
        c.nudgeAudioEdge(start: false, deltaMs: -250);
      }
      await pumpEventQueue();
      expect(c.audioEndDeltaMs, -(3000 - kAdvancedMiningAudioMinDurationMs));
      expect(c.audioWindow!.endMs - c.audioWindow!.startMs, 100);
      // 夹住后往回挪立刻生效（不用先「还清」被夹掉的部分）。
      c.nudgeAudioEdge(start: false, deltaMs: 250);
      expect(c.audioEndDeltaMs, -(3000 - 100) + 250);
    });

    test('按钮发出的 describe 未回来就开拖：旧结果作废，起点仍夹在终点之前', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      // 点一下「起点 +250」：发出 describe(250, 0)，宿主卡住不回。
      host.describeGate = Completer<void>();
      c.nudgeAudioEdge(start: true, deltaMs: 250);
      expect(host.describeCalls.last, <int>[250, 0]);
      // 宿主还没回就抓起点开拖，一路拖过终点。
      c.setAudioEdgeDelta(start: true, deltaMs: 1500, describe: false);
      // 在途的旧请求此时才回来：不能把乐观区间换回按 250 算的窗口。
      host.describeGate!.complete();
      host.describeGate = null;
      await pumpEventQueue();
      expect(c.audioWindow!.startMs, start0 + 1500, reason: '旧 describe 作废');
      c.setAudioEdgeDelta(start: true, deltaMs: 99999, describe: false);
      expect(c.audioStartDeltaMs, 3000 - kAdvancedMiningAudioMinDurationMs);
      await c.refreshAudioWindow();
      expect(c.audioWindow!.durationMs, kAdvancedMiningAudioMinDurationMs);
    });

    test('读屏增减读数按同一套约束夹过', () {
      const AdvancedMiningAudioWindow w = AdvancedMiningAudioWindow(
        startMs: 100,
        endMs: 300,
      );
      expect(advancedMiningSteppedEdgeMs(window: w, start: true, stepMs: 250), (
        increased: 300 - kAdvancedMiningAudioMinDurationMs,
        decreased: 0,
      ));
      expect(
        advancedMiningSteppedEdgeMs(window: w, start: false, stepMs: 250),
        (increased: 550, decreased: 100 + kAdvancedMiningAudioMinDurationMs),
      );
    });

    test('起点不早于 0', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      c.setAudioEdgeDelta(start: true, deltaMs: -start0 - 5000);
      await pumpEventQueue();
      expect(c.audioStartDeltaMs, -start0);
      expect(c.audioWindow!.startMs, 0);
    });

    test('锁定时不动', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      c.startEdit(SentenceContextSlot.prev, 0, c.prev[0]);
      expect(c.locked, isTrue);
      c.setAudioEdgeDelta(start: false, deltaMs: 500);
      expect(c.audioEndDeltaMs, 0);
    });

    test('步长换档：Shift ×10、Ctrl ÷5（不低于最小单位）、同时按以细调为准', () {
      expect(
        advancedMiningStepScaleFor(shift: false, control: false),
        AdvancedMiningStepScale.normal,
      );
      expect(
        advancedMiningStepScaleFor(shift: true, control: false),
        AdvancedMiningStepScale.coarse,
      );
      expect(
        advancedMiningStepScaleFor(shift: false, control: true),
        AdvancedMiningStepScale.fine,
      );
      expect(
        advancedMiningStepScaleFor(shift: true, control: true),
        AdvancedMiningStepScale.fine,
      );
      int s(int base, AdvancedMiningStepScale k, [int min = 10]) =>
          scaleAdvancedMiningStepMs(base, k, minMs: min);
      expect(s(250, AdvancedMiningStepScale.normal), 250);
      expect(s(250, AdvancedMiningStepScale.coarse), 2500);
      expect(s(250, AdvancedMiningStepScale.fine), 50);
      expect(s(50, AdvancedMiningStepScale.fine), 10);
      expect(s(42, AdvancedMiningStepScale.fine, 42), 42, reason: '逐帧细调低不过一帧');
    });

    test('逐帧挪动也吃修饰键：Shift 一次 10 帧，Ctrl 仍是 1 帧', () async {
      final AdvancedMiningController c = await loaded(
        AdvancedMiningController(host.videoPage()),
      );
      c.nudgeVideoEdge(
        first: true,
        forward: true,
        scale: AdvancedMiningStepScale.coarse,
      );
      c.nudgeVideoEdge(
        first: false,
        forward: false,
        scale: AdvancedMiningStepScale.fine,
      );
      expect(c.audioStartDeltaMs, 420);
      expect(c.audioEndDeltaMs, -42);
      c.selectVideoImageMode(VideoMiningImageMode.currentFrame);
      c.nudgeStillFrame(forward: true, scale: AdvancedMiningStepScale.coarse);
      expect(c.buildOverrides().coverFrameAtMs, 725000 + 420);
    });
  });
}
