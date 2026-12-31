/// The `import` / `export` / `part` URIs of a Dart file, every branch of a
/// conditional import among them, read token by token up to the first
/// declaration. The one reader of directives behind the test tooling's import
/// closures (heavy_test_closure.dart: how much a run compiles;
/// suite_inputs.dart: what a suite's green depends on), so it may leave nothing
/// out: comments, annotations, several directives on a line, adjacent and
/// multi-line strings all count as Dart reads them.
///
/// `part of` is left out: whoever compiles a part has come from its library.
library;

/// The directive URIs of [source], and whether they are all of them: false
/// when [source] ends before the first declaration, as the head of a longer
/// file may.
({List<String> uris, bool complete}) dartDirectiveUris(String source) {
  final _Scan s = _Scan(source);
  final List<String> uris = <String>[];
  while (true) {
    s.skipTrivia();
    if (s.done) return (uris: uris, complete: false);
    if (s.at('@')) {
      s.annotation();
      continue;
    }
    final String word = s.word();
    switch (word) {
      case 'library':
        s.toSemicolon();
      case 'import' || 'export':
        uris.addAll(s.toSemicolon());
      case 'part':
        s.skipTrivia();
        final int here = s.i;
        final bool of = s.word() == 'of';
        s.i = here;
        final List<String> found = s.toSemicolon();
        if (!of) uris.addAll(found);
      default:
        return (uris: uris, complete: true);
    }
    if (s.done && !s.closed) return (uris: uris, complete: false);
  }
}

class _Scan {
  _Scan(this.src);

  final String src;
  int i = 0;

  /// The last directive ended with its semicolon.
  bool closed = false;

  bool get done => i >= src.length;
  bool at(String s) => src.startsWith(s, i);

  static bool _isWord(int c) =>
      (c >= 0x61 && c <= 0x7a) ||
      (c >= 0x41 && c <= 0x5a) ||
      (c >= 0x30 && c <= 0x39) ||
      c == 0x5f ||
      c == 0x24;

  /// White space, a BOM, a `#!` line and comments (block comments nest).
  void skipTrivia() {
    if (i == 0) {
      if (at('\uFEFF')) i++;
      if (at('#!')) _line();
    }
    while (!done) {
      final int c = src.codeUnitAt(i);
      if (c == 0x20 || (c >= 0x09 && c <= 0x0d)) {
        i++;
      } else if (at('//')) {
        _line();
      } else if (at('/*')) {
        int depth = 0;
        do {
          if (at('/*')) {
            depth++;
            i += 2;
          } else if (at('*/')) {
            depth--;
            i += 2;
          } else {
            i++;
          }
        } while (depth > 0 && !done);
      } else {
        return;
      }
    }
  }

  void _line() {
    final int end = src.indexOf('\n', i);
    i = end < 0 ? src.length : end + 1;
  }

  String word() {
    final int from = i;
    while (!done && _isWord(src.codeUnitAt(i))) {
      i++;
    }
    return src.substring(from, i);
  }

  /// `@name`, `@a.b<T>(...)`.
  void annotation() {
    i++;
    while (true) {
      skipTrivia();
      word();
      final int here = i;
      skipTrivia();
      if (at('.')) {
        i++;
        continue;
      }
      if (at('<') || at('(')) {
        _balanced();
        if (at('.')) continue;
        final int after = i;
        skipTrivia();
        if (!at('(')) {
          i = after;
          return;
        }
        continue;
      }
      i = here;
      return;
    }
  }

  void _balanced() {
    int depth = 0;
    while (!done) {
      skipTrivia();
      if (done) return;
      final String c = src[i];
      if (c == '(' || c == '<' || c == '[' || c == '{') {
        depth++;
      } else if (c == ')' || c == '>' || c == ']' || c == '}') {
        depth--;
      } else if (_string() != null) {
        continue;
      }
      i++;
      if (depth == 0) return;
    }
  }

  /// The strings up to the next `;`, that one consumed; adjacent ones are one.
  List<String> toSemicolon() {
    closed = false;
    final List<String> out = <String>[];
    bool joins = false;
    while (!done) {
      skipTrivia();
      if (done) break;
      if (at(';')) {
        i++;
        closed = true;
        break;
      }
      final String? s = _string();
      if (s != null) {
        if (joins) {
          out.last = out.last + s;
        } else {
          out.add(s);
        }
        joins = true;
        continue;
      }
      joins = false;
      if (word().isEmpty) i++;
    }
    return out;
  }

  /// The string literal here, consumed, or null when there is none.
  String? _string() {
    final int from = i;
    bool raw = false;
    if (at("r'") || at('r"')) {
      raw = true;
      i++;
    }
    if (!at("'") && !at('"')) {
      i = from;
      return null;
    }
    final String one = src[i];
    final String quote = at(one * 3) ? one * 3 : one;
    i += quote.length;
    final StringBuffer b = StringBuffer();
    while (!done && !at(quote)) {
      if (!raw && at(r'\')) i++;
      if (done) break;
      b.write(src[i]);
      i++;
    }
    i += quote.length;
    return b.toString();
  }
}
