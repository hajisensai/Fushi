/// 云端存储报错文字里能认出来的两类：请求太频繁（等一会儿就好）和空间满了（要用户腾空间）。
enum CloudErrorTextKind { rateLimited, storageFull }

/// 各家限流的字样。Google Drive 的限流消息里也有「Quota exceeded」，所以限流必须先于空间判断。
const List<String> _rateLimitedMarkers = <String>[
  'ratelimitexceeded',
  'rate limit',
  'rate_limit',
  'quota exceeded for quota metric',
  'too_many_requests',
  'too many requests',
  'too_many_write_operations',
  'toomanyrequests',
  'activitylimitreached', // OneDrive / Microsoft Graph
  'throttled', // Graph 的 innerError throttledRequest
];

const List<String> _storageFullMarkers = <String>[
  'storagequotaexceeded',
  'storage quota',
  'insufficient_space',
  'insufficient storage',
  'quotalimitreached', // OneDrive / Microsoft Graph
  'exceeded storage allocation',
  'quota',
];

/// 状态码只认「HTTP 429」「status: 429」「failed: 429」这类写法，不认消息里随便出现的数字。
RegExp _statusCode(int code) =>
    RegExp('(?:http|status(?:code)?|failed|code)[:= ]+$code(?![0-9])');

final RegExp _status429 = _statusCode(429);
final RegExp _status507 = _statusCode(507);

/// 从后端错误的原文认出限流 / 空间满；都不是返回 null。同步报错文案和云端备份副本的错误码共用这一份，
/// 免得同一条错误在两处说成两回事。
CloudErrorTextKind? classifyCloudErrorText(String text) {
  final String l = text.toLowerCase();
  if (_status429.hasMatch(l) || _rateLimitedMarkers.any(l.contains)) {
    return CloudErrorTextKind.rateLimited;
  }
  if (_status507.hasMatch(l) || _storageFullMarkers.any(l.contains)) {
    return CloudErrorTextKind.storageFull;
  }
  return null;
}
