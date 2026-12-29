import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart';

import '../../ftpconnect.dart';
import '../ftp_reply.dart';
import '../ftp_socket.dart';
import '../utils.dart';

typedef FileProgress = void Function(
    double progressInPercent, int totalReceived, int fileSize);

class FTPFile {
  final FTPSocket _socket;

  FTPFile(this._socket);

  Future<bool> rename(String sOldName, String sNewName) async {
    FTPReply sResponse = await (_socket.sendCommand('RNFR $sOldName'));
    if (sResponse.code != 350) {
      return false;
    }

    sResponse = await (_socket.sendCommand('RNTO $sNewName'));
    return sResponse.isSuccessCode();
  }

  Future<bool> delete(String? sFilename) async {
    FTPReply sResponse = await (_socket.sendCommand('DELE $sFilename'));

    return sResponse.isSuccessCode();
  }

  Future<bool> exist(String sFilename) async {
    return await size(sFilename) != -1;
  }

  Future<int> size(String? sFilename) async {
    try {
      FTPReply sResponse = await (_socket.sendCommand('SIZE $sFilename'));
      if (!sResponse.isSuccessCode() &&
          _socket.transferType != TransferType.binary) {
        //check if ascii mode get refused
        //change to binary mode if ascii mode refused
        final socketTransferTypeBackup = _socket.transferType;
        await _socket.setTransferType(TransferType.binary);
        sResponse = await (_socket.sendCommand('SIZE $sFilename'));
        //back to default mode
        await _socket.setTransferType(socketTransferTypeBackup);
      }
      return int.parse(sResponse.message.replaceAll('213 ', ''));
    } catch (e) {
      return -1;
    }
  }

  /// Fushi: read exactly [length] bytes from [offset] through EOF in TYPE I.
  /// Returns null for unsupported REST. On failure discard the control session:
  /// a restart marker or a transfer reply may still be pending.
  Future<List<int>?> downloadTail(
    String remoteName, {
    required int offset,
    required int length,
  }) async {
    if (offset < 0 ||
        length <= 0 ||
        remoteName.contains(RegExp(r'[\r\n\x00]'))) {
      throw ArgumentError('Invalid FTP tail request');
    }
    if (_socket.transferType != TransferType.binary) {
      throw FTPConnectException('Binary transfer required');
    }
    final Duration timeout = Duration(seconds: _socket.timeout);
    final FTPReply passive = await _socket.openDataTransferChannel();
    final int port = Utils.parsePort(passive.message, _socket.supportIPV6);
    if (port <= 0 || port > 65535) {
      throw FTPConnectException('Invalid passive port');
    }
    // RFC 3659: no intervening command (including PASV or SIZE) before RETR.
    if (offset > 0) {
      final FTPReply rest = await _socket.sendCommand('REST $offset');
      if (const <int>{500, 501, 502, 504}.contains(rest.code)) return null;
      if (rest.code != 350) {
        throw FTPConnectException('FTP REST failed (${rest.code})');
      }
    }
    // Only use the configured host, never the address in the PASV reply.
    // Keep the raw socket until TLS is ready, so even a stalled handshake
    // can be closed in finally. Never fall back to clear text under PROT P.
    RawSocket data =
        await RawSocket.connect(_socket.host, port, timeout: timeout);
    final BytesBuilder bytes = BytesBuilder(copy: false);
    final FTPReply initial;
    // ftpconnect uses the last code in a batch. A 226 after a 426 can
    // acknowledge an aborted transfer; it must never certify those bytes.
    bool completed(FTPReply reply) =>
        (reply.code == 226 || reply.code == 250) &&
        !RegExp(r'(^|\n)[45]\d{2}[ -]').hasMatch(reply.message as String);
    try {
      initial = await _socket.sendCommand('RETR $remoteName');
      if (initial.code != 125 && initial.code != 150 && !completed(initial)) {
        throw FTPConnectException('FTP RETR failed (${initial.code})');
      }
      if (_socket.securityType != SecurityType.ftp) {
        data = await RawSecureSocket.secure(data, host: _socket.host)
            .timeout(timeout);
      }
      data.writeEventsEnabled = false;
      await for (final RawSocketEvent event in data.timeout(timeout)) {
        if (event == RawSocketEvent.readClosed ||
            event == RawSocketEvent.closed) break;
        if (event != RawSocketEvent.read) continue;
        final int remaining = length - bytes.length;
        // At most one extra byte is needed to detect a server ignoring REST.
        final Uint8List? chunk = data.read(remaining + 1);
        if (chunk == null) continue;
        if (chunk.length > remaining) {
          throw FTPConnectException(
              'FTP tail too long (REST ignored or size changed)');
        }
        bytes.add(chunk);
        if (bytes.length == length && data is RawSecureSocket) {
          // Some FTPS servers wait for the peer to finish TLS shutdown
          // before closing the data connection. Keep reading to EOF so a
          // server ignoring REST cannot make an oversized tail look valid.
          data.shutdown(SocketDirection.send);
        }
      }
    } finally {
      await data.close();
    }
    // ftpconnect reports the last reply code if 150 and 226 arrive together.
    if (initial.code == 125 || initial.code == 150) {
      final FTPReply done = await _socket.readResponse();
      if (!completed(done)) {
        throw FTPConnectException('FTP transfer failed (${done.code})');
      }
    }
    if (bytes.length != length) {
      throw FTPConnectException(
          'Short FTP tail (${bytes.length} of $length bytes)');
    }
    return bytes.takeBytes();
  }

  Future<bool> download(
    String? sRemoteName,
    File fLocalFile, {
    FileProgress? onProgress,
  }) async {
    _socket.logger.log('Download $sRemoteName to ${fLocalFile.path}');
    //check for file existence and init totalData to receive
    int fileSize = 0;
    fileSize = await FTPFile(_socket).size(sRemoteName);
    if (fileSize == -1) {
      throw FTPConnectException('Remote File $sRemoteName does not exist!');
    }

    // Enter passive mode
    FTPReply response = await _socket.openDataTransferChannel();

    //the response will be the file, witch will be loaded with another socket
    _socket.sendCommandWithoutWaitingResponse('RETR $sRemoteName');

    // Data Transfer Socket
    int lPort = Utils.parsePort(response.message, _socket.supportIPV6);
    _socket.logger.log('Opening DataSocket to Port $lPort');
    final Socket dataSocket = await Socket.connect(_socket.host, lPort,
        timeout: Duration(seconds: _socket.timeout));
    // Test if second socket connection accepted or not
    response = await _socket.readResponse();
    //some server return two lines 125 and 226 for transfer finished
    bool isTransferCompleted = response.isSuccessCode();
    if (!isTransferCompleted && response.code != 125 && response.code != 150) {
      dataSocket.destroy();
      throw FTPConnectException('Connection refused. ', response.message);
    }

    // Changed to listen mode instead so that it's possible to send information back on downloaded amount
    _socket.logger.log('Start downloading...');
    var sink = fLocalFile.openWrite(mode: FileMode.writeOnly);
    var received = 0;
    // Fushi: a transfer that breaks off lets go of the local file too.
    try {
      await dataSocket.listen((data) {
        sink.add(data);
        if (onProgress != null) {
          received += data.length;
          var percent = ((received / fileSize) * 100).toStringAsFixed(2);
          //in case that the file size is 0, then pass directly 100
          double percentVal = double.tryParse(percent) ?? 100;
          if (percentVal.isInfinite || percentVal.isNaN) percentVal = 100;
          onProgress(percentVal, received, fileSize);
        }
      }).asFuture();

      await dataSocket.close();
      await sink.flush();
    } catch (_) {
      dataSocket.destroy();
      rethrow;
    } finally {
      await sink.close();
    }

    if (!isTransferCompleted) {
      //Test if All data are well transferred
      response = await _socket.readResponse();
      if (!response.isSuccessCode()) {
        throw FTPConnectException('Transfer Error.', response.message);
      }
    }

    _socket.logger.log('File Downloaded!');
    return true;
  }

  /// Upload File [fFile] to the current directory with [remoteName] (using filename if not set)
  Future<bool> upload(
    File fFile, {
    String remoteName = '',
    FileProgress? onProgress,
  }) async {
    _socket.logger.log('Upload File: ${fFile.path}');

    // Enter passive mode
    FTPReply response = await _socket.openDataTransferChannel();

    // Store File
    String sFilename = remoteName;
    if (sFilename.isEmpty) {
      sFilename = basename(fFile.path);
    }

    // The response is the file to upload, witch will be managed by another socket
    _socket.sendCommandWithoutWaitingResponse('STOR $sFilename');

    // Data Transfer Socket
    int iPort = Utils.parsePort(response.message, _socket.supportIPV6);
    _socket.logger.log('Opening DataSocket to Port $iPort');
    final Socket dataSocket = await Socket.connect(_socket.host, iPort);
    //Test if second socket connection accepted or not
    response = await _socket.readResponse();
    //some server return two lines 125 and 226 for transfer finished
    bool isTransferCompleted = response.isSuccessCode();
    if (!isTransferCompleted && response.code != 125 && response.code != 150) {
      dataSocket.destroy();
      throw FTPConnectException('Connection refused. ', response.message);
    }

    _socket.logger.log('Start uploading...');

    var received = 0;
    int fileSize = await fFile.length();

    // Fushi: read here rather than hand the socket a stream of the file. When
    // the connection dropped the socket left that stream open, and with it the
    // file: on Windows it could not be deleted or renamed until the app quit.
    final RandomAccessFile source = await fFile.open();
    try {
      while (true) {
        final List<int> data = await source.read(64 * 1024);
        if (data.isEmpty) break;
        dataSocket.add(data);
        await dataSocket.flush();
        if (onProgress != null) {
          received += data.length;
          var percent = ((received / fileSize) * 100).toStringAsFixed(2);
          //in case that the file size is 0, then pass directly 100
          double percentVal = double.tryParse(percent) ?? 100;
          if (percentVal.isInfinite || percentVal.isNaN) percentVal = 100;
          onProgress(percentVal, received, fileSize);
        }
      }
    } catch (_) {
      dataSocket.destroy();
      rethrow;
    } finally {
      await source.close();
    }
    await dataSocket.close();

    if (!isTransferCompleted) {
      // Test if All data are well transferred
      response = await _socket.readResponse();
      if (!response.isSuccessCode()) {
        throw FTPConnectException('Transfer Error.', response.message);
      }
    }

    _socket.logger.log('File Uploaded!');
    return true;
  }
}
