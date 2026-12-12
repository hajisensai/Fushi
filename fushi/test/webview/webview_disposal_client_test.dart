// tests-for-changes: third_party/flutter_inappwebview_android/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

const String _root =
    '../third_party/flutter_inappwebview_android/android/src/main/java/'
    'com/pichillilorenzo/flutter_inappwebview_android/webview/in_app_webview';

String _jdk(String name) {
  final String? home = Platform.environment['JAVA_HOME'];
  if (home != null) {
    final File tool = File(
      '$home/bin/$name${Platform.isWindows ? '.exe' : ''}',
    );
    if (tool.existsSync()) return tool.path;
  }
  return name;
}

void main() {
  test('BUG-6127 插件在释放通道前转交回调，普通和兼容客户端都记录 renderer 退出', () {
    String source(String name) =>
        maskComments(File('$_root/$name.java').readAsStringSync());
    final String view = source('InAppWebView');
    final String dispose = view.substring(
      view.indexOf('public void dispose()'),
    );
    final int begin = dispose.indexOf(
      'if (!disposalClient.begin(this)) return;',
    );
    final int release = dispose.indexOf('channelDelegate.dispose();');
    expect(begin, greaterThanOrEqualTo(0));
    expect(release, greaterThan(begin));
    expect(
      dispose.indexOf('disposalClient.afterRelease(this);'),
      greaterThan(release),
    );
    expect(dispose, isNot(contains('setWebViewClient(')));
    expect(dispose, isNot(contains('loadUrl(')));
    for (final String name in <String>[
      'InAppWebViewClient',
      'InAppWebViewClientCompat',
    ]) {
      final String client = source(name);
      final int exit = client.indexOf(
        'if (webView.disposalClient.rendererExited(view)) return true;',
      );
      expect(exit, greaterThanOrEqualTo(0), reason: name);
      expect(
        client.indexOf('webView.channelDelegate.onRenderProcessGone('),
        greaterThan(exit),
        reason: name,
      );
    }
  });

  test('BUG-6127 释放前、中、后 renderer 退出均按生命周期接管并只销毁一次', () async {
    final Directory tmp = await Directory.systemTemp.createTemp(
      'webview-disposal-',
    );
    addTearDown(() => tmp.delete(recursive: true));
    final List<String> sources = <String>[
      File('$_root/WebViewDisposalClient.java').absolute.path,
    ];
    for (final MapEntry<String, String> file in _fixtures.entries) {
      final File out = File('${tmp.path}/${file.key}');
      await out.parent.create(recursive: true);
      await out.writeAsString(file.value);
      sources.add(out.path);
    }
    final ProcessResult compile = await Process.run(_jdk('javac'), <String>[
      '-encoding',
      'UTF-8',
      '-d',
      tmp.path,
      ...sources,
    ]);
    expect(compile.exitCode, 0, reason: compile.stderr.toString());
    final ProcessResult result = await Process.run(_jdk('java'), <String>[
      '-ea',
      '-cp',
      tmp.path,
      'com.pichillilorenzo.flutter_inappwebview_android.webview.in_app_webview.Lifecycle',
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    expect(result.stdout.toString().trim(), 'PASS 5');
  });
}

// Only the Android boundary is stubbed. javac compiles the vendored client itself.
const Map<String, String> _fixtures = <String, String>{
  'android/os/Build.java': r'''
package android.os;
public class Build { public static class VERSION_CODES { public static final int O = 26; } }
''',
  'androidx/annotation/RequiresApi.java': r'''
package androidx.annotation;
public @interface RequiresApi { int api(); }
''',
  'android/view/ViewParent.java': r'''
package android.view;
public interface ViewParent {}
''',
  'android/view/ViewGroup.java': r'''
package android.view;
public class ViewGroup implements ViewParent {
  public void removeView(android.webkit.WebView view) {
    if (view.parent != this) throw new AssertionError("double removal");
    view.parent = null;
  }
}
''',
  'android/webkit/RenderProcessGoneDetail.java': r'''
package android.webkit;
public class RenderProcessGoneDetail {}
''',
  'android/webkit/WebViewClient.java': r'''
package android.webkit;
public class WebViewClient {
  public void onPageFinished(WebView view, String url) {}
  public boolean onRenderProcessGone(WebView view, RenderProcessGoneDetail detail) { return false; }
}
''',
  'android/webkit/WebView.java': r'''
package android.webkit;
public class WebView {
  public android.view.ViewParent parent = new android.view.ViewGroup();
  public WebViewClient client;
  public int navigations, destroyed;
  public void setWebViewClient(WebViewClient value) { client = value; }
  public android.view.ViewParent getParent() { return parent; }
  public void loadUrl(String url) {
    if (!"about:blank".equals(url) || destroyed > 0) throw new AssertionError(url);
    navigations++;
  }
  public void destroy() {
    if (parent != null || ++destroyed > 1) throw new AssertionError("invalid destroy");
  }
}
''',
  'Lifecycle.java': r'''
package com.pichillilorenzo.flutter_inappwebview_android.webview.in_app_webview;
import android.webkit.WebView;

public class Lifecycle {
  public static void main(String[] args) {
    for (int exit = 0; exit < 5; exit++) {
      WebViewDisposalClient owner = new WebViewDisposalClient();
      WebView v = new WebView();
      if (exit == 0) assert !owner.rendererExited(v) : "active client must notify Dart";
      assert owner.begin(v);
      assert !owner.begin(v);
      if (exit != 0) assert v.client == owner;
      if (exit == 1) assert v.client.onRenderProcessGone(v, null);
      if (exit == 2) assert owner.rendererExited(v) : "queued on old client";
      assert v.destroyed == 0 : "cleanup still in progress";
      owner.afterRelease(v);
      if (exit < 3) {
        assert v.navigations == 0 && v.destroyed == 1;
      } else {
        assert v.navigations == 1 && v.destroyed == 0;
        v.client.onPageFinished(v, "https://previous.example/");
        assert v.destroyed == 0;
        if (exit == 3) assert v.client.onRenderProcessGone(v, null);
        if (exit == 4) v.client.onPageFinished(v, "about:blank");
      }
      assert v.destroyed == 1;
      assert owner.onRenderProcessGone(v, null);
      owner.onPageFinished(v, "about:blank");
      owner.afterRelease(v);
      assert !owner.begin(v);
      assert v.destroyed == 1;
    }
    System.out.println("PASS 5");
  }
}
''',
};
