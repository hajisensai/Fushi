import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// Executes the production resolver on the JVM. Only the Android boundary is
/// replaced: PackageManager exposes a mutable set of currently enabled providers
/// and SharedPreferences is an in-memory map (the user's "Anki app" choice).
/// Each scenario changes that state within one Java process, without invalidation.
void main() {
  const String javaRoot = 'android/app/src/main/java/app/fushi/reader';
  late Directory sandbox;

  String jdkTool(String name) {
    final String? javaHome = Platform.environment['JAVA_HOME'];
    if (javaHome != null) {
      final File executable = File(
        '$javaHome/bin/$name${Platform.isWindows ? '.exe' : ''}',
      );
      if (executable.existsSync()) return executable.path;
    }
    return name;
  }

  setUpAll(() async {
    sandbox = Directory.systemTemp.createTempSync('ankidroid-live-target-');
    addTearDown(() => sandbox.deleteSync(recursive: true));
    final List<String> sources = <String>[];
    for (final MapEntry<String, String> fixture in _javaFixtures.entries) {
      final File source = File('${sandbox.path}/${fixture.key}');
      source.parent.createSync(recursive: true);
      source.writeAsStringSync(fixture.value);
      sources.add(source.path);
    }
    final File production = File('$javaRoot/AnkiDroidTarget.java');
    sources.add(production.absolute.path);
    final ProcessResult compile = await Process.run(jdkTool('javac'), <String>[
      '-encoding',
      'UTF-8',
      '-d',
      sandbox.path,
      ...sources,
    ]);
    expect(
      compile.exitCode,
      0,
      reason:
          'Production Java must compile: ${compile.stdout}\n'
          '${compile.stderr}',
    );
  });

  for (final String scenario in <String>[
    'absent-available-absent',
    'parallel-main-priority',
    'provider-disabled-reenabled',
    'kuma3-fork-main-priority',
    'preferred-kuma3-over-main',
    'preferred-rejects-unknown-package',
    'installed-in-candidate-order',
  ]) {
    test('resolver observes $scenario within the same process', () async {
      final ProcessResult result = await Process.run(jdkTool('java'), <String>[
        '-cp',
        sandbox.path,
        'app.fushi.reader.LiveTargetHarness',
        scenario,
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout.toString().trim(), 'PASS $scenario');
    });
  }

  test('long-lived helper resolves its provider on each operation', () {
    final String helper = maskComments(
      File('$javaRoot/AnkiDroidHelper.java').readAsStringSync(),
    );
    expect(
      RegExp(
        r'private\s+(?:final\s+)?AnkiProvider\s+\w+\s*[;=]',
      ).hasMatch(helper),
      isFalse,
      reason: 'A helper may outlive installation, removal or provider changes.',
    );
    expect(
      methodBody(helper, 'public AnkiProvider getApi()'),
      contains('AnkiProviders.forContext(mContext)'),
      reason:
          'Rechecking availability must also refresh the provider instance.',
    );
    for (final String signature in <String>[
      'private SparseArray<List<AnkiNote>> findDuplicateNotesByKeys(',
      'public Long findModelIdByName(',
      'public Long findDeckIdByName(',
    ]) {
      expect(
        methodBody(helper, signature),
        contains('getApi()'),
        reason: '$signature must use a current operation-local provider.',
      );
    }
  });
}

const Map<String, String> _javaFixtures = <String, String>{
  'android/content/Context.java': r'''
package android.content;
import android.content.pm.PackageManager;
public abstract class Context {
    public static final int MODE_PRIVATE = 0;
    public abstract PackageManager getPackageManager();
    public abstract SharedPreferences getSharedPreferences(String name, int mode);
    // AnkiDroidTarget 的「Anki 应用」选择文件所在目录（每个 Context 一个临时目录）。
    private java.io.File noBackupDir;
    public java.io.File getNoBackupFilesDir() {
        if (noBackupDir == null) {
            try {
                noBackupDir = java.nio.file.Files.createTempDirectory("fushi-nobackup").toFile();
            } catch (java.io.IOException e) {
                throw new IllegalStateException(e);
            }
        }
        return noBackupDir;
    }
}
''',
  'android/content/SharedPreferences.java': r'''
package android.content;
public interface SharedPreferences {
    String getString(String key, String defValue);
    Editor edit();
    interface Editor {
        Editor putString(String key, String value);
        Editor remove(String key);
        void apply();
    }
}
''',
  'android/content/pm/PackageManager.java': r'''
package android.content.pm;
public abstract class PackageManager {
    public abstract ProviderInfo resolveContentProvider(String authority, int flags);
}
''',
  'android/content/pm/ProviderInfo.java': r'''
package android.content.pm;
public class ProviderInfo {}
''',
  'android/net/Uri.java': r'''
package android.net;
// The resolver does not use Uri; these signatures compile its unrelated rebase API.
public abstract class Uri {
    public abstract String getAuthority();
    public abstract Builder buildUpon();
    public abstract static class Builder {
        public abstract Builder authority(String authority);
        public abstract Uri build();
    }
}
''',
  'app/fushi/reader/LiveTargetHarness.java': r'''
package app.fushi.reader;

import android.content.Context;
import android.content.pm.PackageManager;
import android.content.pm.ProviderInfo;
import android.content.SharedPreferences;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

public final class LiveTargetHarness {
    private static final String MAIN = "com.ichi2.anki";
    // BUG-2370：必须是官方**真实发布过**的并行版包名（小写后缀，见
    // 上游 tools/parallel-package-release.sh 的 customSuffix）。此前这里写的是
    // 自己编的 ".A"，与当时同样写错的生产候选表一起错，于是这条用例恒绿——
    // 用户装着 AnkiDroid.E 被判「未安装」，这个「实跑 resolve」的测试却毫无反应。
    private static final String PARALLEL = MAIN + ".e";
    // 改版 AnkiDroid：kuma3 Anki 的 release 包名（上游 build.gradle 的 onVariants 钉死）。
    private static final String KUMA3 = "io.github.pedrubik2000.kuma3";

    private static final class MutablePackages extends PackageManager {
        final Set<String> authorities = new HashSet<>();

        void enable(String packageName) {
            authorities.add(packageName + ".flashcards");
        }

        void disable(String packageName) {
            authorities.remove(packageName + ".flashcards");
        }

        @Override public ProviderInfo resolveContentProvider(String authority, int flags) {
            return authorities.contains(authority) ? new ProviderInfo() : null;
        }
    }

    /** In-memory SharedPreferences; edits land on apply(), like the real one. */
    private static final class MemoryPrefs implements SharedPreferences {
        final Map<String, String> values = new HashMap<>();
        @Override public String getString(String key, String defValue) {
            return values.containsKey(key) ? values.get(key) : defValue;
        }
        @Override public Editor edit() {
            final Map<String, String> puts = new HashMap<>();
            final List<String> removes = new ArrayList<>();
            return new Editor() {
                @Override public Editor putString(String key, String value) { puts.put(key, value); return this; }
                @Override public Editor remove(String key) { removes.add(key); return this; }
                @Override public void apply() {
                    for (String key : removes) values.remove(key);
                    values.putAll(puts);
                }
            };
        }
    }

    private static final class Device extends Context {
        final MutablePackages packages = new MutablePackages();
        final Map<String, MemoryPrefs> prefs = new HashMap<>();
        @Override public PackageManager getPackageManager() { return packages; }
        @Override public SharedPreferences getSharedPreferences(String name, int mode) {
            return prefs.computeIfAbsent(name, k -> new MemoryPrefs());
        }
    }

    private static void expectPreferred(Device device, String expected) {
        String actual = AnkiDroidTarget.preferredPackage(device);
        if (expected == null ? actual != null : !expected.equals(actual)) {
            throw new AssertionError("Expected preferred " + expected + ", got " + actual);
        }
    }

    private static void expectSet(boolean accepted, String why) {
        if (!accepted) throw new AssertionError(why);
    }

    private static void expectTarget(Device device, String expected) {
        AnkiDroidTarget actual = AnkiDroidTarget.resolve(device);
        if (expected == null) {
            if (actual != null) throw new AssertionError("Expected unavailable, got " + actual.packageName);
            return;
        }
        if (actual == null || !expected.equals(actual.packageName)) {
            throw new AssertionError("Expected " + expected + ", got " +
                (actual == null ? "unavailable" : actual.packageName));
        }
        if (!(expected + ".flashcards").equals(actual.authority) ||
            !(expected + ".permission.READ_WRITE_DATABASE").equals(actual.permission)) {
            throw new AssertionError("Provider authority and permission must follow the selected package");
        }
        if (actual.isMainBuild() != MAIN.equals(expected)) {
            throw new AssertionError("Provider implementation selection must follow the selected package");
        }
    }

    public static void main(String[] args) {
        Device device = new Device();
        switch (args[0]) {
            case "absent-available-absent":
                expectTarget(device, null);
                device.packages.enable(MAIN);
                expectTarget(device, MAIN);
                device.packages.disable(MAIN);
                expectTarget(device, null);
                break;
            case "parallel-main-priority":
                device.packages.enable(PARALLEL);
                expectTarget(device, PARALLEL);
                device.packages.enable(MAIN);
                expectTarget(device, MAIN);
                device.packages.disable(MAIN);
                expectTarget(device, PARALLEL);
                device.packages.disable(PARALLEL);
                expectTarget(device, null);
                break;
            case "provider-disabled-reenabled":
                device.packages.enable(MAIN);
                expectTarget(device, MAIN);
                device.packages.disable(MAIN);
                expectTarget(device, null);
                device.packages.enable(MAIN);
                expectTarget(device, MAIN);
                break;
            case "kuma3-fork-main-priority":
                device.packages.enable(KUMA3);
                expectTarget(device, KUMA3);
                device.packages.enable(MAIN);
                expectTarget(device, MAIN);
                device.packages.disable(MAIN);
                expectTarget(device, KUMA3);
                device.packages.disable(KUMA3);
                expectTarget(device, null);
                break;
            case "preferred-kuma3-over-main":
                // kuma3 is meant to sit next to AnkiDroid; the user's choice wins
                // over the fixed order, and a missing choice falls back to it.
                device.packages.enable(MAIN);
                device.packages.enable(KUMA3);
                expectTarget(device, MAIN);
                expectSet(AnkiDroidTarget.setPreferredPackage(device, KUMA3), "kuma3 is a candidate");
                expectPreferred(device, KUMA3);
                expectTarget(device, KUMA3);
                device.packages.disable(KUMA3);
                expectTarget(device, MAIN);
                expectPreferred(device, KUMA3);
                device.packages.enable(KUMA3);
                expectTarget(device, KUMA3);
                device.packages.disable(MAIN);
                device.packages.disable(KUMA3);
                expectTarget(device, null);
                device.packages.enable(MAIN);
                device.packages.enable(KUMA3);
                expectSet(AnkiDroidTarget.setPreferredPackage(device, null), "null resets to automatic");
                expectPreferred(device, null);
                expectTarget(device, MAIN);
                break;
            case "preferred-rejects-unknown-package":
                // A package the manifest does not declare can never be reached.
                device.packages.enable(MAIN);
                device.packages.enable("com.example.notanki");
                if (AnkiDroidTarget.setPreferredPackage(device, "com.example.notanki")) {
                    throw new AssertionError("Unknown package must be rejected");
                }
                expectPreferred(device, null);
                // A stale stored value (candidate removed later) reads as automatic.
                device.getSharedPreferences(AnkiDroidTarget.PREFS_NAME, Context.MODE_PRIVATE)
                    .edit().putString(AnkiDroidTarget.KEY_PREFERRED_PACKAGE, "com.example.notanki").apply();
                expectPreferred(device, null);
                expectTarget(device, MAIN);
                break;
            case "installed-in-candidate-order": {
                device.packages.enable(KUMA3);
                device.packages.enable(PARALLEL);
                device.packages.enable(MAIN);
                List<String> names = new ArrayList<>();
                for (AnkiDroidTarget target : AnkiDroidTarget.installed(device)) names.add(target.packageName);
                List<String> expected = List.of(MAIN, PARALLEL, KUMA3);
                if (!expected.equals(names)) {
                    throw new AssertionError("Expected " + expected + ", got " + names);
                }
                break;
            }
            default: throw new AssertionError("Unknown scenario: " + args[0]);
        }
        System.out.println("PASS " + args[0]);
    }
}
''',
};
