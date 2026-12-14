import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/web_browser/tabs/web_browser_tab.dart';

/// 架构重构 M3（审计 web-browser-shell-rebuild）：加载进度每变一个百分点都会更新，
/// 以前它走整对象的 notifyListeners，浏览器外壳（顶栏、标签条、侧栏、底栏）跟着整页
/// 重建。进度现在只经 [WebBrowserTab.progressListenable] 通知，只有进度条订阅它。
void main() {
  test('进度变化只通知 progressListenable，不通知整对象', () {
    final WebBrowserTab tab = WebBrowserTab(
      id: 't1',
      url: Uri.parse('https://example.com/'),
    );
    addTearDown(tab.dispose);
    int shell = 0;
    int progress = 0;
    tab.addListener(() => shell++);
    tab.progressListenable.addListener(() => progress++);

    tab.update(loading: true);
    expect(shell, 1, reason: '开始加载是外壳要知道的状态');
    final int baseline = progress;

    for (int i = 1; i <= 50; i++) {
      tab.update(progress: i / 100);
    }
    expect(shell, 1, reason: '进度变化不得触发整对象通知');
    expect(progress - baseline, 50);
    expect(tab.progress, 0.5);

    tab.update(loading: false);
    expect(shell, 2);
    expect(tab.progress, 1, reason: '加载结束进度归 1');
  });

  test('不在加载时进度更新被忽略', () {
    final WebBrowserTab tab = WebBrowserTab(id: 't2', url: null);
    addTearDown(tab.dispose);
    int progress = 0;
    tab.progressListenable.addListener(() => progress++);
    tab.update(progress: 0.3);
    expect(tab.progress, 1);
    expect(progress, 0);
  });
}
