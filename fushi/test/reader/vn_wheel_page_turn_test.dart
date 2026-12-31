import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_engine_sources.dart';
import '../helpers/source_guard.dart';

/// BUG-2364: VN has a paginator but no `paginationMetrics`. The shared wheel
/// listener must route that mode into `onWheelPaginate` instead of rejecting it
/// at the regular paged-shell capability gate. The listener asks the mode's
/// strategy (`viewportScrollsNatively()`, host contract) and never inspects
/// pagination geometry fields.
void main() {
  late String wheelBody;

  setUpAll(() {
    final String source = readerEngineFile('install');
    final int listener = bodyEngineWheelListenerStart(source);
    expect(source.indexOf('function _fushiSwipeTurnsPage() {'), isNonNegative);
    expect(
      listener,
      greaterThan(source.indexOf('function _fushiSwipeTurnsPage() {')),
    );
    expect(listener, isNonNegative);
    expect(
      listener,
      lessThan(source.indexOf('window.fushiProgressDetails = function()')),
    );
    wheelBody = balancedBlockFrom(
      source,
      source.indexOf('{', listener),
      lexicon: SourceLexicon.js,
    );
  });

  test('VN paginator shape reproduces the former capability mismatch', () {
    final String shell = readerEngineModeJs(ReaderViewMode.vn);
    expect(shell, contains('paginate: function(direction)'));
    expect(
      shell,
      isNot(contains('paginationMetrics:')),
      reason: 'VN advances logical screens and does not expose CSS columns',
    );
  });

  test(
    'production wheel listener routes VN through the shared paged handler',
    () {
      final Directory temp = Directory.systemTemp.createTempSync(
        'fushi-vn-wheel-',
      );
      final File payload = File('${temp.path}/payload.json')
        ..writeAsStringSync(jsonEncode(<String, String>{'body': wheelBody}));
      late final ProcessResult result;
      try {
        result = Process.runSync(
          'node',
          <String>['-e', _wheelRouteRunner, payload.path],
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
      } finally {
        temp.deleteSync(recursive: true);
      }
      expect(
        result.exitCode,
        0,
        reason:
            'VN wheel route runner failed:\n'
            'stdout=${result.stdout}\nstderr=${result.stderr}',
      );
      expect(result.stdout.toString().trim(), 'OK');
    },
  );
}

const String _wheelRouteRunner = r'''
const fs = require('fs');
const body = JSON.parse(fs.readFileSync(process.argv[1], 'utf8')).body;
function assert(value, message) {
  if (!value) throw new Error(message);
}

const listener = new Function(
  'window',
  '_handlePagedWheelTick',
  'C',
  'Date',
  'e',
  body,
);

function route({reader}) {
  let calls = 0;
  listener(
    {fushiReader: reader},
    () => { calls++; },
    {},
    Date,
    {deltaX: 0, deltaY: 120, preventDefault() {}},
  );
  return calls;
}

// Non-scrolling modes (R.nonScrollingSemantics: paginated and VN).
const nonScrolling = {viewportScrollsNatively() { return false; }, scrollOverflowingScreen() { return false; }, paginate() {}};
assert(route({reader: nonScrolling}) === 1,
  'VN paginator without paginationMetrics must reach the shared wheel handler');
assert(route({reader: {...nonScrolling, paginationMetrics: {}}}) === 1,
  'regular paged mode must keep its existing wheel route');
assert(route({reader: {...nonScrolling, scrollOverflowingScreen() { return true; }}}) === 0,
  'a VN block bigger than the screen scrolls first and does not turn the page');
assert(route({reader: null}) === 0,
  'missing reader must remain rejected');

process.stdout.write('OK');
''';
