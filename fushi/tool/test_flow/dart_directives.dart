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

/// The directive URIs of [source]; whether they are all of them: [complete] is
/// false when [source] ends before the first declaration, as the head of a
/// longer file may; and whether it ends in the middle of something ([cut]). A
/// whole file that is [cut] was not understood: what it says it imports is not
/// known.
({List<String> uris, bool complete, bool cut}) dartDirectiveUris(
  String source,
) {
  final _Scan s = _Scan(source);
  final List<String> uris = <String>[];
  ({List<String> uris, bool complete, bool cut}) ends({required bool cut}) =>
      (uris: uris, complete: false, cut: cut);
  // An annotation that has not yet come to what it is of.
  bool pending = false;
  while (true) {
    s.skipTrivia();
    if (s.done) return ends(cut: pending || s.broken);
    if (s.at('@')) {
      s.annotation();
      if (s.broken) return ends(cut: true);
      pending = true;
      continue;
    }
    pending = false;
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
        // One of the words above may go on where [source] does not.
        if (s.done && _words.any((String w) => w.startsWith(word))) {
          return ends(cut: true);
        }
        return (uris: uris, complete: true, cut: false);
    }
    if (s.broken) return ends(cut: true);
  }
}

const List<String> _words = <String>['library', 'import', 'export', 'part'];

class _Scan {
  _Scan(this.src);

  final String src;
  int i = 0;

  /// The text ended inside a directive, an annotation, a string or a comment.
  bool broken = false;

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
        if (depth > 0) broken = true;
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

  /// `@name`, `@a.b<T>.c(...)`.
  void annotation() {
    i++;
    while (true) {
      skipTrivia();
      word();
      int here = i;
      skipTrivia();
      if (at('<')) {
        // Only here is a `<` a bracket: in the arguments it compares.
        _enclosed(types: true);
        if (broken) return;
        here = i;
        skipTrivia();
      }
      if (at('.')) {
        i++;
        continue;
      }
      if (at('(')) {
        _enclosed(types: false);
      } else {
        i = here;
      }
      return;
    }
  }

  /// From the bracket here to past the one that closes it.
  void _enclosed({required bool types}) {
    int depth = 0;
    while (true) {
      skipTrivia();
      if (done) {
        broken = true;
        return;
      }
      if (_string() != null) continue;
      final String c = src[i];
      i++;
      if ('([{'.contains(c) || (types && c == '<')) {
        depth++;
      } else if (')]}'.contains(c) || (types && c == '>')) {
        if (--depth == 0) return;
      }
    }
  }

  /// The strings up to the next `;`, that one consumed; adjacent ones are one.
  /// One with an escape or an expression in it is not read here, so the text is
  /// not understood ([broken]) rather than taken for another name.
  List<String> toSemicolon() {
    final List<String> out = <String>[];
    bool joins = false;
    while (!done) {
      skipTrivia();
      if (done) break;
      if (at(';')) {
        i++;
        return out;
      }
      final String? s = _string();
      if (s != null) {
        if (_computed) {
          broken = true;
          return out;
        }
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
    broken = true;
    return out;
  }

  /// Whether the last string literal said something else than its text: it has
  /// an escape or an expression.
  bool _computed = false;

  /// The string literal here, consumed, or null when there is none.
  String? _string() {
    _computed = false;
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
    bool computed = false;
    while (!done && !at(quote)) {
      // `$name` is no more a name of a file than `${...}`.
      if (!raw && (at(r'\') || at(r'$'))) computed = true;
      if (!raw && at(r'${')) {
        // An expression, with quotes of its own.
        final int from = i;
        i++;
        _enclosed(types: false);
        b.write(src.substring(from, i));
        continue;
      }
      if (!raw && at(r'\')) i++;
      if (done) break;
      b.write(src[i]);
      i++;
    }
    if (done) broken = true;
    i += quote.length;
    // Set last: an expression in it has strings of its own.
    _computed = computed;
    return b.toString();
  }
}
