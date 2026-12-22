// 源码守卫：台词浮窗竖排（反馈 HnEEvaQ-VJ）的 Dart ↔ native 接线。
//
// 竖排几何本身（换列、命中、标点字形、避头、字距、注音留白）由 native 测试
// windows/runner/tests/lyric_vertical_text_test.cpp 在真实 DirectWrite / Direct2D 上
// 验；Dart 测试跑不了 C++，这里只锁窗口确实用了那份几何，并锁住几条两轴语义。
import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

void main() {
  final String window = File(
    'windows/runner/floating_lyric_window.cpp',
  ).readAsStringSync();
  final String cmake = File('windows/runner/CMakeLists.txt').readAsStringSync();
  final String render = compactCode(
    methodBody(window, 'void FloatingLyricWindow::Render('),
  );

  test('正文与注音用同一套方向，注音画在 RubyLane 给出的留白里', () {
    expect(render, contains('ApplyDirection(text_format_.Get())'));
    expect(render, contains('ApplyDirection(ruby_format_.Get())'));
    expect(render, contains('RubyLane(box,vertical_active_,ruby_gap_px)'));
  });

  test('竖排下垂直对齐偏好管列的排布（起边 = 右沿）', () {
    expect(
      render,
      contains(
        '(style_.vertical_alignment==1||overflow)'
        '?DWRITE_PARAGRAPH_ALIGNMENT_NEAR',
      ),
    );
  });

  test('换方向时滚动偏移回到开头（两个方向的偏移不是同一根轴）', () {
    expect(
      compactCode(methodBody(window, 'void FloatingLyricWindow::UpdateStyle(')),
      contains(
        'if(style.vertical_text!=style_.vertical_text){scroll_offset_px_=0.0f;}',
      ),
    );
  });

  test('native 竖排测试挂在 runner 构建上', () {
    expect(
      cmake,
      contains(
        r'add_dependencies(${BINARY_NAME} fushi_windows_lyric_vertical_text_gate)',
      ),
    );
  });
}
