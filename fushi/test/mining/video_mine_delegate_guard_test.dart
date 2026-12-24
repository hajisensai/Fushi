import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 源码扫描守卫（TODO-1000 Phase 0）：`_mineVideoCard` 委托 ImmersionMiningEngine 后，
/// 必须保住三条现有行为，给「零行为变更」立证据（防 documentTitle/记账/失败反馈回归）。
///
/// 扫描前先剥掉行注释：否则把 `final String? documentTitle = ...` 降级成注释、生产改回
/// 裸 `_title`，守卫仍会命中注释里的字面量而变绿（假绿）。
void main() {
  final String src = maskComments(
    File(
      'lib/src/pages/implementations/video_fushi/lookup_mining.part.dart',
    ).readAsStringSync(),
  );

  test('delegate passes playlist documentTitle (TODO-761 guard)', () {
    final String mineBody = methodBody(
      src,
      'Future<MinePopupResult> _mineVideoCard({',
    );
    expect(
      mineBody,
      contains('final String? documentTitle = _videoMiningDocumentTitle();'),
      reason:
          'queued mining must snapshot the playlist-aware title at tap time',
    );
    const String reqMarker = 'ImmersionMiningRequest(';
    final String request = enclosingCall(
      mineBody,
      anchorIndex(mineBody, reqMarker) + reqMarker.length,
    ).text;
    expect(request, contains('documentTitle: documentTitle,'));
    expect(request, isNot(contains('documentTitle: _title,')));
  });

  test('accounting stays on describeMineOutcome().record, not hand-rolled', () {
    expect(src.contains('described.record'), isTrue);
    expect(src.contains('success && updateNote == null'), isFalse);
  });

  test('aborted branch still surfaces an OSD (no silent failure)', () {
    // 不陪等的制卡（带 retry）走结果卡 _showMineOsd，其余走 _showOsd：两条都是可见提示。
    final String branch = balancedBlockFrom(
      src,
      anchorIndex(src, 'if (res.aborted) {'),
    );
    expect(branch, contains('_showOsd('));
    expect(branch, contains('_showMineOsd('));
  });
}
