/// AnkiDroid MethodChannel 假实现共用的 native 回包形状（与
/// `fushi/android/.../AnkiChannelHandler.java` 同一契约）。各测试的通道假实现都经这里
/// 造回包，native 契约改了只改这一处。

/// 假 native 解析出的那份 AnkiDroid 的包名（官方版）。
const String kFakeAnkiDroidPackage = 'com.ichi2.anki';

/// native `addNote` 的回包（拍板台 pr5240a）：新 note 的 id 连同它落进的那份 AnkiDroid。
Map<String, Object> ankiDroidAddNoteReply(
  int noteId, {
  String package = kFakeAnkiDroidPackage,
}) => <String, Object>{'noteId': noteId, 'package': package};

/// native `findNotesBySourceId` 的回包：候选 id 连同这次查询落在的那份 AnkiDroid。
Map<String, Object> ankiDroidSourceLookupReply(
  List<int> noteIds, {
  String package = kFakeAnkiDroidPackage,
}) => <String, Object>{'noteIds': noteIds, 'package': package};
