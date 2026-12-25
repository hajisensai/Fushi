import 'dart:io';

import 'package:test/test.dart';
import 'package:xml/xml.dart';

/// 顶层 `<dict>`（或 [dict]）里 [key] 对应的值节点；没有这个键返回 null。注释不是
/// 元素节点，注释里提到的键名不算。
XmlElement? _plistValue(XmlElement dict, String key) {
  for (final XmlElement k in dict.findElements('key')) {
    if (k.innerText == key) return k.nextElementSibling;
  }
  return null;
}

XmlElement _infoPlist() => XmlDocument.parse(
  File('ios/Runner/Info.plist').readAsStringSync(),
).rootElement.getElement('dict')!;

void main() {
  test('iOS adopts UIScene lifecycle for Flutter implicit engine startup', () {
    final XmlElement plist = _infoPlist();
    final String appDelegate = File(
      'ios/Runner/AppDelegate.swift',
    ).readAsStringSync();

    final XmlElement? manifest = _plistValue(
      plist,
      'UIApplicationSceneManifest',
    );
    expect(manifest, isNotNull);
    expect(
      _plistValue(manifest!, 'UIApplicationSupportsMultipleScenes')?.name.local,
      'false',
    );
    final XmlElement? configurations = _plistValue(
      manifest,
      'UISceneConfigurations',
    );
    expect(configurations, isNotNull);
    final XmlElement? windowScenes = _plistValue(
      configurations!,
      'UIWindowSceneSessionRoleApplication',
    );
    expect(windowScenes, isNotNull);
    final XmlElement scene = windowScenes!.findElements('dict').single;
    expect(
      _plistValue(scene, 'UISceneDelegateClassName')?.innerText,
      r'$(PRODUCT_MODULE_NAME).SceneDelegate',
    );
    expect(_plistValue(scene, 'UISceneStoryboardFile')?.innerText, 'Main');

    expect(appDelegate, contains('FlutterImplicitEngineDelegate'));
    expect(appDelegate, contains('didInitializeImplicitFlutterEngine'));
    expect(
      appDelegate,
      contains(
        'GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)',
      ),
    );
    expect(
      appDelegate,
      contains('engineBridge.applicationRegistrar.messenger()'),
    );
    expect(
      appDelegate,
      isNot(contains('window?.rootViewController as? FlutterViewController')),
      reason:
          'Flutter UIScene migration forbids grabbing the root controller '
          'during didFinishLaunching; channels must be registered from the '
          'implicit engine bridge.',
    );
  });

  test('iOS SceneDelegate preserves Fushi URL callbacks under UIScene', () {
    final File sceneDelegate = File('ios/Runner/SceneDelegate.swift');
    expect(sceneDelegate.existsSync(), isTrue);
    final String src = sceneDelegate.readAsStringSync();

    expect(src, contains('class SceneDelegate: FlutterSceneDelegate'));
    expect(src, contains('willConnectTo session'));
    expect(src, contains('openURLContexts'));
    expect(src, contains('deliverUrl'));
    expect(src, contains('connectionOptions.urlContexts'));
  });

  test('iOS implements splash color MethodChannel used during startup', () {
    final String appDelegate = File(
      'ios/Runner/AppDelegate.swift',
    ).readAsStringSync();

    expect(appDelegate, contains('FushiChannelName.splash'));
    expect(appDelegate, contains('getSplashColor'));
    expect(appDelegate, contains('LaunchScreen'));
  });

  test('iOS keeps debug frame override off but enables ProMotion builds', () {
    final String project = File(
      'ios/Runner.xcodeproj/project.pbxproj',
    ).readAsStringSync();
    final XmlElement? frameDuration = _plistValue(
      _infoPlist(),
      'CADisableMinimumFrameDurationOnPhone',
    );

    expect(
      frameDuration,
      isNotNull,
      reason:
          'Keep the source plist key explicit; otherwise flutter build may '
          'auto-upgrade the file back to true and put Debug at iOS 27 risk.',
    );
    expect(
      frameDuration!.name.local,
      'false',
      reason:
          'The source plist fallback stays false so Debug remains safe even '
          'before target build-setting overrides are applied.',
    );

    final String thinBinaryScript = _shellScript(project, 'Thin Binary');
    expect(thinBinaryScript, contains('CADisableMinimumFrameDurationOnPhone'));
    expect(thinBinaryScript, contains(r'\"$CONFIGURATION\" = \"Debug\"'));
    expect(
      thinBinaryScript,
      contains('Set :CADisableMinimumFrameDurationOnPhone false'),
      reason:
          'BUG-642: Debug keeps the override disabled because iOS 27 beta '
          'crashes in FlutterEngine VSyncClient when the key is true.',
    );
    expect(
      thinBinaryScript,
      contains('Set :CADisableMinimumFrameDurationOnPhone true'),
      reason:
          'BUG-647: Profile/Release final app plists must opt into '
          'iPhone ProMotion/high-refresh frame pacing.',
    );
    expect(
      thinBinaryScript.indexOf('CADisableMinimumFrameDurationOnPhone'),
      lessThan(thinBinaryScript.indexOf('embed_and_thin')),
      reason:
          'The final app Info.plist must be patched before Flutter thin/'
          'embed and before code signing.',
    );
  });
}

String _shellScript(String project, String phaseName) {
  final String escapedName = RegExp.escape(phaseName);
  final RegExp re = RegExp(
    '$escapedName'
    r' \*/ = \{\s*isa = PBXShellScriptBuildPhase;[\s\S]*?'
    r'shellScript = "([\s\S]*?)";',
  );
  final RegExpMatch? match = re.firstMatch(project);
  expect(
    match,
    isNotNull,
    reason: 'Missing Runner shell script phase $phaseName',
  );
  return match!.group(1)!;
}
