library fushi_dictionary;

// 零 Flutter 子集（引擎 / 无头服务端只 import 这一层）。
export 'fushi_dictionary_core.dart';
// 阅读器/词典查词共用的文本选区模型（依赖 material 的 TextSelection，留在全 barrel）。
export 'src/models/fushi_text_selection.dart';

// 以下依赖 Flutter / 平台插件，只供 app 使用。
export 'src/engine/dictionary.dart';
export 'src/engine/dictionary_language_tags.dart';
export 'src/engine/dictionary_utils.dart';
export 'src/engine/fushidicts.dart' hide FushiDictsEngine;
// HBK-AUDIT-098: do NOT export the raw FFI bindings. The Ffi* Struct mirrors
// hold Pointer<Utf8> fields owned by native malloc/free and are only valid
// between an FFI call and its matching free. Exposing them as package public
// API would let consumers hold pointers past the free boundary (use-after-free
// the type system presents as valid). fushidicts.dart imports the bindings via
// a relative path; only the safe FushiDicts wrapper + Hoshi* data classes are public.
export 'src/frequency/frequency_rank.dart';
export 'src/formats/dictionary_format.dart';
export 'src/formats/dictionary_downloader.dart';
export 'src/formats/dictionary_update_service.dart';
export 'src/formats/yomichan_dictionary_format.dart';
export 'src/formats/abbyy_lingvo_format.dart';
export 'src/formats/migaku_dictionary_format.dart';
export 'src/formats/mdict_format.dart';
export 'src/language/language.dart';
export 'src/language/language_base.dart';
export 'src/language/language_utils.dart';
export 'src/language/ruby_text.dart';
export 'src/language/implementations/japanese_language.dart';
export 'src/models/dictionary_operations_params.dart';
