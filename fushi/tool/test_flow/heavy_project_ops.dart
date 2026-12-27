// Portable command vocabulary for external project jobs. Both the client
// and the shared scheduler validate this normalized argv. Source paths and
// the local build directory are resolved before a job reaches this layer.
const int kHeavyProjectToolsSince = 83;

/// A closed list of tool names the worker may prepare in its own cache.
/// A request never specifies an executable, package URL or version.
const Map<String, String> kCloudGuestPackages = <String, String>{
  'go': 'go',
  'dotnet-sdk': 'dotnet-sdk',
  'jdk': 'jdk',
  'gradle': 'gradle',
  'c-cpp': 'make',
};

const Map<String, List<String>> kHeavyProjectToolCommands =
    <String, List<String>>{
      'go': <String>['test', 'vet', 'build'],
      'dotnet': <String>['test', 'build'],
      'cmake': <String>['--build'],
      'ctest': <String>[],
      'gradle': <String>['test', 'check', 'build'],
      'gradlew': <String>['test', 'check', 'build'],
    };

String? heavyProjectToolProfile(String exe) => switch (exe) {
  'go' || 'dotnet' || 'cmake' || 'gradle' => exe,
  'ctest' => 'cmake',
  'gradlew' => 'gradle',
  _ => null,
};

/// Exact verbs, also used for result evidence and the minimum generation.
const Map<String, Set<String>> kHeavyProjectOperations = <String, Set<String>>{
  'go': <String>{'go-test', 'go-vet', 'go-build'},
  'dotnet': <String>{'dotnet-test', 'dotnet-build'},
  'cmake': <String>{'cmake-test', 'cmake-build'},
  'gradle': <String>{
    'gradle-test',
    'gradle-check',
    'gradle-build',
    'gradlew-test',
    'gradlew-check',
    'gradlew-build',
  },
};

const Set<String> kHeavyProjectTestOps = <String>{
  'go-test',
  'dotnet-test',
  'cmake-test',
  'gradle-test',
  'gradlew-test',
};

bool heavyProjectCmakeTarget(String name) =>
    RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.+-]*$').hasMatch(name) &&
    !RegExp(
      r'install|package|deploy|publish|upload|release|sign|push|clean|\.\.|^(?:test|run_tests)$',
      caseSensitive: false,
    ).hasMatch(name);

bool _simpleSelector(String s) =>
    !s.contains('..') && RegExp(r'^[a-zA-Z0-9_./^$-]+$').hasMatch(s);

final RegExp _positive = RegExp(r'^[1-9][0-9]*$');
final RegExp _package = RegExp(
  r'^\./[a-zA-Z0-9_][\w.-]*(?:/[a-zA-Z0-9_][\w.-]*)*(?:/\.\.\.)?$',
);
final RegExp _dotnet = RegExp(
  r'^(?:[a-zA-Z0-9_][\w.-]*/)*[a-zA-Z0-9_][\w.-]*\.(?:csproj|fsproj|vbproj|sln|slnx)$',
);
final RegExp _gradle = RegExp(
  r'^:?(?:[a-zA-Z0-9_][\w.-]*:)*(test|check|build)$',
);

bool heavyProjectGoPackage(String s) =>
    s == '.' || s == './...' || _package.hasMatch(s);
bool heavyProjectDotnetFile(String s) => _dotnet.hasMatch(s);
String? heavyProjectGradleTask(String s) =>
    s.contains('..') ? null : _gradle.firstMatch(s)?[1];

bool _go(String verb, List<String> args) {
  bool packages = false;
  final Set<String> options = <String>{};
  for (final String a in args) {
    if (heavyProjectGoPackage(a)) {
      packages = true;
      continue;
    }
    if (packages || verb != 'go-test' || !options.add(a.split('=').first)) {
      return false;
    }
    if (const <String>{'-v', '-short', '-failfast'}.contains(a)) continue;
    if (RegExp(r'^-(?:count|parallel)=[1-9][0-9]*$').hasMatch(a)) continue;
    if (RegExp(r'^-timeout=[1-9][0-9]*(?:ms|s|m|h)$').hasMatch(a)) continue;
    if (a.startsWith('-run=') && _simpleSelector(a.substring(5))) continue;
    return false;
  }
  return true;
}

bool _cmake(String verb, String a) {
  if (RegExp(
    r'^--config=(?:Debug|Release|RelWithDebInfo|MinSizeRel)$',
  ).hasMatch(a)) {
    return true;
  }
  if (a.startsWith('--parallel=') && _positive.hasMatch(a.substring(11))) {
    return true;
  }
  if (verb == 'cmake-build') {
    return a.startsWith('--target=') && heavyProjectCmakeTarget(a.substring(9));
  }
  if (a.startsWith('--tests-regex=')) return _simpleSelector(a.substring(14));
  if (a.startsWith('--timeout=')) return _positive.hasMatch(a.substring(10));
  return const <String>{
    '--output-on-failure',
    '--verbose',
    '--no-tests=error',
  }.contains(a);
}

bool _dotnetOption(String verb, String a) =>
    a == '--nologo' ||
    RegExp(r'^--configuration=(?:Debug|Release)$').hasMatch(a) ||
    RegExp(r'^--framework=net[0-9]+\.[0-9]+$').hasMatch(a) ||
    RegExp(
      r'^--verbosity=(?:quiet|minimal|normal|detailed|diagnostic)$',
    ).hasMatch(a) ||
    (verb == 'dotnet-test' &&
        RegExp(r'^--filter=[a-zA-Z0-9_.=~!-]+$').hasMatch(a));

bool _gradleOption(String verb, String a) =>
    a == '--stacktrace' ||
    a == '--info' ||
    RegExp(r'^--warning-mode=(?:all|fail|summary|none)$').hasMatch(a) ||
    (verb.endsWith('-test') &&
        RegExp(r'^--tests=[a-zA-Z0-9_.*$]+$').hasMatch(a));

/// A second check at the wire boundary, even for a locally prepared request.
bool heavyProjectToolArgs(String verb, List<String> args) {
  if (args.any(
    (String s) => s.isEmpty || s.contains(RegExp(r'[\x00-\x20\x7f]')),
  )) {
    return false;
  }
  final String? profile = heavyProjectToolProfile(verb.split('-').first);
  if (profile == null ||
      kHeavyProjectOperations[profile]?.contains(verb) != true) {
    return false;
  }
  if (profile == 'go') return _go(verb, args);
  int start = 0;
  if (profile == 'gradle') {
    if (args.isEmpty ||
        heavyProjectGradleTask(args.first) != verb.split('-').last) {
      return false;
    }
    start = 1;
  } else if (profile == 'dotnet' &&
      args.isNotEmpty &&
      heavyProjectDotnetFile(args.first)) {
    start = 1;
  }
  final Set<String> seen = <String>{};
  for (final String a in args.skip(start)) {
    if (!seen.add(a.split('=').first) &&
        !(profile == 'gradle' && a.startsWith('--tests='))) {
      return false;
    }
    final bool ok = switch (profile) {
      'dotnet' => _dotnetOption(verb, a),
      'cmake' => _cmake(verb, a),
      'gradle' => _gradleOption(verb, a),
      _ => false,
    };
    if (!ok) return false;
  }
  return true;
}
