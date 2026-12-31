// A stdout and a stderr that a full disk does not end the process with.
//
// `heavy.dart ... > x.log 2>&1` with the log on a disk with nothing left: the
// write fails, and dart:io reports that later, as an error of the sink nobody
// waits for. It ended the process, before the cleanup that would have made room
// (BUG-6948). Waiting for it instead (`stderr.done.ignore()`) ends the sink: all
// that comes after is lost too, the verdict of the run with it.
//
// Here what does not fit is lost and nothing else: once there is room again,
// what is written then is there.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'free_space.dart' show isDiskFull;

/// Runs [body], in which [stdout] and [stderr] are such, whoever writes to them.
T withLastingOutput<T>(T Function() body) {
  late final Stdout out = _LastingOutput(stdout);
  late final Stdout err = _LastingOutput(stderr);
  // Not in there, where they would be these themselves.
  final Zone outside = Zone.current;
  return IOOverrides.runZoned(
    body,
    stdout: () => outside.run(() => out),
    stderr: () => outside.run(() => err),
  );
}

/// Writes at once, as [Stdout] does: what was written before an `exit` is there.
class _LastingOutput implements Stdout {
  _LastingOutput(this._sink);

  final Stdout _sink;

  /// What [_sink] is bound to; null from a write that failed to the next one.
  StreamController<List<int>>? _to;

  /// Whether [_sink] still has to let go of the one before (a few microtasks),
  /// and what is written meanwhile.
  bool _ending = false;
  final List<List<int>> _held = <List<int>>[];

  @override
  void add(List<int> data) {
    if (_ending) {
      _held.add(data);
    } else {
      (_to ??= _bind()).add(data);
    }
  }

  StreamController<List<int>> _bind() {
    final StreamController<List<int>> to = StreamController<List<int>>(
      sync: true,
      // The write failed.
      onCancel: () {
        _to = null;
        _ending = true;
      },
    );
    unawaited(
      _sink
          .addStream(to.stream)
          .then<void>(
            (Object? _) {},
            onError: (Object e, StackTrace s) {
              _ending = false;
              final List<List<int>> held = _held.toList();
              _held.clear();
              held.forEach(add);
              // Whoever read it is gone, say: as ever.
              if (!isDiskFull(e)) Zone.current.handleUncaughtError(e, s);
            },
          ),
    );
    return to;
  }

  @override
  void write(Object? object) => add(encoding.encode('$object'));

  @override
  void writeln([Object? object = '']) => write('$object$lineTerminator');

  @override
  void writeAll(Iterable<Object?> objects, [String sep = '']) =>
      write(objects.join(sep));

  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      Zone.current.handleUncaughtError(error, stackTrace ?? StackTrace.current);

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach(add);

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}

  @override
  Future<Object?> get done => _sink.done;

  @override
  Encoding get encoding => _sink.encoding;

  @override
  set encoding(Encoding encoding) => _sink.encoding = encoding;

  @override
  String get lineTerminator => _sink.lineTerminator;

  @override
  set lineTerminator(String terminator) => _sink.lineTerminator = terminator;

  @override
  IOSink get nonBlocking => _sink.nonBlocking;

  @override
  bool get hasTerminal => _sink.hasTerminal;

  @override
  int get terminalColumns => _sink.terminalColumns;

  @override
  int get terminalLines => _sink.terminalLines;

  @override
  bool get supportsAnsiEscapes => _sink.supportsAnsiEscapes;
}
