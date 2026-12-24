/// 存成一段编码文本的偏好的解码结果：文本没变就还是同一个对象。
///
/// 页面直接读偏好、不在自己的状态里另存一份（另存的那份切配置后停在旧值），又不必每次
/// build 都重解一遍；按对象身份记忆化派生的消费方也不会白白重算。
final class DecodedPref<T> {
  /// 用 [_decode] 解码。
  DecodedPref(this._decode);

  final T Function(String encoded) _decode;
  ({String encoded, T value})? _last;

  /// [encoded] 的解码结果。
  T of(String encoded) {
    final ({String encoded, T value})? last = _last;
    if (last != null && last.encoded == encoded) return last.value;
    final T value = _decode(encoded);
    _last = (encoded: encoded, value: value);
    return value;
  }
}
