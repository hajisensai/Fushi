import 'package:flutter/services.dart';
import 'package:fushi/src/utils/misc/channel_constants.dart';

class IosUrlEventChannel {
  const IosUrlEventChannel._();

  static const MethodChannel _method = FushiChannels.urlEvents;
  static const EventChannel _events = FushiChannels.urlEventsStream;

  static Future<String?> getInitialUrl() =>
      _method.invokeMethod<String>('getInitialUrl');

  static Stream<String> get urls => _events
      .receiveBroadcastStream()
      .where((event) => event is String)
      .cast<String>();
}
