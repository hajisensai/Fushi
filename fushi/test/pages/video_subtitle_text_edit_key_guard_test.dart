// BUG-4821：字幕手改的存储键（视频 + 字幕源）必须在弹输入框之前取。输入框开着的时候
// 字幕源可能被换掉（整轨转文字 / ASR 恰好完成并换源）；关闭后再取键，这条改动就存到
// 新源名下——原来那条字幕没改成，新源里多一条对不上的覆盖。
//
// 源码守卫：编辑流程挂在整页 State 的 part 上，起整页做 widget 测试要带播放器与库，
// 这里钉住「键先于任何 await 取、保存只用传进来的键」这两条结构性质。窗口按花括号
// 配对取（[methodBody]），门按外层 if 块结构取（[enclosingIfConditions]）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 紧凑条件 [gate]（[compactCode] 之后）按顶层 `&&` 切出的各项；去掉包住整项的冗余
/// 括号。顶层出现 `||` 时不是合取式，返回 null；其余结构（`?:` 等）留在项里由调用方比对。
List<String>? topLevelConjuncts(String gate) {
  String strip(String term) {
    String t = term;
    while (t.startsWith('(') && t.endsWith(')')) {
      int depth = 0;
      bool wraps = true;
      for (int i = 0; i < t.length; i++) {
        if (t[i] == '(') depth++;
        if (t[i] == ')') depth--;
        if (depth == 0 && i < t.length - 1) {
          wraps = false;
          break;
        }
      }
      if (!wraps) break;
      t = t.substring(1, t.length - 1);
    }
    return t;
  }

  final String whole = strip(gate);
  final List<String> terms = <String>[];
  int depth = 0;
  int from = 0;
  for (int i = 0; i < whole.length; i++) {
    final String c = whole[i];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') depth--;
    if (depth != 0) continue;
    if (whole.startsWith('||', i)) return null;
    if (whole.startsWith('&&', i)) {
      terms.add(strip(whole.substring(from, i)));
      from = i + 2;
      i++;
    }
  }
  terms.add(strip(whole.substring(from)));
  return terms;
}

void main() {
  final String source = File(
    'lib/src/pages/implementations/video_fushi/subtitle_text_edit.part.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');

  /// [body] 代码里第一个 `await` 的下标（注释 / 字符串里的不算）。
  int firstAwait(String body) =>
      RegExp(
        r'(?<![A-Za-z0-9_$])await(?![A-Za-z0-9_$])',
      ).firstMatch(maskCommentsAndStrings(body))?.start ??
      -1;

  test('编辑字幕：存储键在第一个 await（暂停 / 弹输入框）之前取，并原样交给保存', () {
    final String edit = methodBody(
      source,
      'Future<void> _editCueText(AudioCue cue)',
    );
    final String code = maskComments(edit);
    final int keys = code.indexOf(
      'final _SubtitleTextOverrideKeys keys = _subtitleTextOverrideKeys;',
    );
    expect(keys, isNonNegative);
    expect(keys, lessThan(firstAwait(edit)));
    expect(keys, lessThan(code.indexOf('showFushiTextInputDialog(')));
    expect(
      compactCode(edit),
      contains('await_saveCueTextOverride(cue,edited,keys);'),
    );
  });

  test('保存只用调用方给的键，不在写库时重新读「当前源」', () {
    final String save = methodBody(
      source,
      'Future<void> _saveCueTextOverride(',
    );
    final String code = maskComments(save);
    expect(code, contains('final String videoKey = keys.videoKey;'));
    expect(code, contains('final String sourceKey = keys.sourceKey;'));
    expect(containsIdentifier(save, '_subtitleTextOverrideVideoKey'), isFalse);
    expect(containsIdentifier(save, '_subtitleTextOverrideSourceKey'), isFalse);
    expect(
      containsIdentifier(save, '_subtitleTextOverrideVideoKeyOf'),
      isFalse,
    );

    // 写完时当前层已经换了就不重读（当前层没有变化）。「当前层」要么现读
    // [_subtitleTextOverrideKeys]，要么按写库前捕获的那一程现算
    // （`_subtitleTextOverrideKeysOf(session)`，H2 起 await 之后经捕获的那一程读写）。
    final Iterable<Match> reloads = identifierCall(
      '_reloadSubtitleTextOverrides',
    ).allMatches(maskCommentsAndStrings(save));
    expect(reloads, hasLength(1), reason: '保存后的重读只有一处');
    final List<String> gates = enclosingIfConditions(
      save,
      reloads.single.start,
    ).map(compactCode).toList();
    // 判据按条件的顶层 `&&` 项（括号配对切分）判，不按子串：`!session.isCurrent`、
    // 把 `&&` 换成 `||`、再多挂一个合取项都不是这条门。门只能是两种形态之一——
    //   旧形态：`keys == _subtitleTextOverrideKeys`；
    //   H2 形态：`session.isCurrent && keys == _subtitleTextOverrideKeysOf(session)`（项序不限）。
    final bool comparesKeysWithCurrentLayer = gates.any((String gate) {
      final List<String>? terms = topLevelConjuncts(gate);
      if (terms == null) return false;
      final Set<String> set = terms.toSet();
      if (set.length != terms.length) return false;
      return (set.length == 1 &&
              set.contains('keys==_subtitleTextOverrideKeys')) ||
          (set.length == 2 &&
              set.contains('session.isCurrent') &&
              set.contains('keys==_subtitleTextOverrideKeysOf(session)'));
    });
    expect(
      comparesKeysWithCurrentLayer,
      isTrue,
      reason: '重读必须落在「保存的键 == 此刻当前层的键」的门内；外层门：$gates',
    );
    if (gates.any((String g) => g.contains('_subtitleTextOverrideKeysOf('))) {
      // 按捕获的那一程现算：那一程必须在第一个 await 之前取（取的是发起保存时的当前程）。
      final int captured = code.indexOf(
        'final VideoEpisodeSession session = _episodeSlot.current;',
      );
      expect(captured, isNonNegative);
      expect(captured, lessThan(firstAwait(save)));
    }
  });
}
