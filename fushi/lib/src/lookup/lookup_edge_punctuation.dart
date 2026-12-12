// 查词串「首尾标点 / 符号剥离」的单一真相。
//
// 查词前 `normalizeLookupTerm`用 [lookupEdgePunctuationRegex]
// 剥掉查询串句首 / 句尾的标点与符号（『「"（ 等），引擎从剥离串的 0 位匹配，回报的
// 匹配长度也以剥离串为坐标系。任何要把匹配长度画回**原始**文本的界面（剪贴板面板
// BUG-773、视频字幕查词高亮 BUG-2091）都必须先跳过这段被剥掉的句首前缀，否则高亮
// 落在括号上、尾部少一截。
//
// 独立成文件是为了让不依赖 AppModel 的取词层（`subtitleTranscriptLookupSpan`）与
// AppModel 的查词清洗共用同一条正则，不各写一份。
//
// 正则与实现住在 `package:fushi_dictionary`（`lookup_text.dart`，本机查词管线的清洗
// 用的就是它）；本文件只是 app 内取词层的 import 入口。
library;

export 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show lookupEdgePunctuationRegex, leadingPunctuationStripUnits;
