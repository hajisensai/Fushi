import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../ftpconnect.dart';
import 'ftp_reply.dart';

/// Fushi: splits the control connection into replies (RFC 959, 4.2) and hands
/// them out one at a time, in order, as soon as they are complete.
///
/// A reply is a line `NNN text`, or `NNN-text` up to and including the line
/// `NNN text` with the same code. How the bytes were cut into packets does not
/// matter: `150` and `226` arriving together are two replies, and half a line
/// is not one yet.
class FTPReplyReader {
  FTPReplyReader(this._socket) {
    _socket.writeEventsEnabled = false;
    subscription = _socket.listen(
      (RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          _drain();
        } else if (event == RawSocketEvent.readClosed ||
            event == RawSocketEvent.closed) {
          _drain();
          _end('Connection closed by the server');
        }
      },
      onError: (Object error) => _end('Connection lost: $error'),
      onDone: () => _end('Connection closed'),
    );
  }

  final RawSocket _socket;

  /// Handed to [RawSecureSocket.secure] when the connection is upgraded.
  late final StreamSubscription<RawSocketEvent> subscription;

  final BytesBuilder _line = BytesBuilder();
  final List<List<int>> _lines = <List<int>>[];
  int? _multilineCode;
  final List<List<List<int>>> _replies = <List<List<int>>>[];
  Completer<void>? _waiting;
  String? _ended;

  /// Forgets replies nobody asked for. Called before a command is sent: what
  /// is already here cannot be the answer to it.
  void discardStale() => _replies.clear();

  Future<FTPReply> next(Duration timeout) async {
    if (_replies.isEmpty) {
      final String? ended = _ended;
      if (ended != null) throw FTPConnectException(ended);
      final Completer<void> waiting = _waiting = Completer<void>();
      try {
        await waiting.future.timeout(
          timeout,
          onTimeout: () => throw FTPConnectException(
            'Timeout reached for Receiving response !',
          ),
        );
      } finally {
        _waiting = null;
      }
    }
    final String text = _replies
        .removeAt(0)
        .map((List<int> line) => utf8.decode(line).trim())
        .join('\n');
    final String last = text.substring(text.lastIndexOf('\n') + 1);
    return FTPReply(int.parse(last.substring(0, 3)), text);
  }

  void _drain() {
    // [RawSocket.read] without a length may only be called while bytes are
    // available: dart:io asserts it and reports a read error otherwise.
    while (_socket.available() > 0) {
      final Uint8List? bytes = _socket.read();
      if (bytes == null) return;
      int start = 0;
      for (int i = 0; i < bytes.length; i++) {
        if (bytes[i] != 0x0A) continue;
        _line.add(Uint8List.sublistView(bytes, start, i));
        _acceptLine(_line.takeBytes());
        start = i + 1;
      }
      _line.add(Uint8List.sublistView(bytes, start));
    }
  }

  void _acceptLine(List<int> raw) {
    final List<int> line = raw.isNotEmpty && raw.last == 0x0D
        ? raw.sublist(0, raw.length - 1)
        : raw;
    final int? code = _codeOf(line);
    final bool continues = line.length > 3 && line[3] == 0x2D;
    final int? open = _multilineCode;
    if (open == null) {
      // Not a reply line and not inside one: nothing to attach it to.
      if (code == null) return;
      _lines.add(line);
      if (continues) {
        _multilineCode = code;
        return;
      }
    } else {
      _lines.add(line);
      if (code != open || continues) return;
      _multilineCode = null;
    }
    _replies.add(List<List<int>>.of(_lines));
    _lines.clear();
    _wake();
  }

  /// The three digits a reply line starts with, followed by a space, a dash or
  /// nothing; null for any other line.
  static int? _codeOf(List<int> line) {
    if (line.length < 3) return null;
    if (line.length > 3 && line[3] != 0x20 && line[3] != 0x2D) return null;
    int code = 0;
    for (int i = 0; i < 3; i++) {
      final int digit = line[i] - 0x30;
      if (digit < 0 || digit > 9) return null;
      code = code * 10 + digit;
    }
    return code;
  }

  void _end(String reason) {
    _ended ??= reason;
    final Completer<void>? waiting = _waiting;
    if (waiting != null && !waiting.isCompleted && _replies.isEmpty) {
      waiting.completeError(FTPConnectException(_ended!));
    }
  }

  void _wake() {
    final Completer<void>? waiting = _waiting;
    if (waiting != null && !waiting.isCompleted) waiting.complete();
  }
}
