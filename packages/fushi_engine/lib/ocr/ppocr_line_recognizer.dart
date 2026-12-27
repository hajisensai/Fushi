/// PP-OCRv6 文本行识别器（CTC，PaddlePaddle/PP-OCRv6_small_rec_onnx，Apache-2.0）。
///
/// 只识别**横排行**。竖排行 manga-ocr 更准（小假名、中日异体字、『』「」都是
/// 查词的生死线，PP 在这些上会「读对了字读错了形」），横排行 manga-ocr 则幻觉
/// 95%+ 而 PP 只有 5%（2026-09-11 对拍 + 2026-09-13 用户真实页复测）。
///
/// IO 规格（已核实：该 repo 的 `inference.yml` + PaddleOCR `RecResizeImg` /
/// `CTCLabelDecode`，与对拍脚本 `ppocr.py` 逐步对齐）：
///
/// - 输入 `x` float32 [1,3,48,W]，**BGR**、`(x/255 - 0.5) / 0.5`。行图等比缩放到
///   高 48，宽 `ceil(48 * w / h)`；W = max(320, 该宽)，右侧零填充。
/// - 输出 [1,T,V] 逐帧 logits；索引 0 = blank，1..V-2 = 字典，V-1 = 空格
///   （`use_space_char`）。官方 PP-OCRv6 small rec 的字典是 `inference.yml` 的
///   `character_dict`（18708 项，V = 18710）；漫画微调 rec 自带纯文本字典
///   （[PpOcrCharacterDictFormat.plainText]，V 由字典行数决定）。V 与词表长度
///   不等时识别直接抛错。
/// - 解码：逐帧 argmax，合并相邻重复，去 blank。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:image/image.dart' as img;

import 'package:fushi_engine/media/image_kernels.dart';
import 'package:fushi_engine/ocr/ocr_glyph_boxes.dart';
import 'package:fushi_engine/ocr/ocr_inference.dart';
import 'package:fushi_engine/ocr/ocr_types.dart' show OcrCropBounds;

/// 输入高。
const int kPpRecHeight = 48;

/// 最小输入宽（`RecResizeImg.image_shape` = [3,48,320]）。
const int kPpRecMinWidth = 320;

/// 从 `inference.yml` 文本解析 `character_dict` 列表。
///
/// 不引入 YAML 依赖：该文件里的字典项只有两种形式——裸字符（含 U+3000 全角
/// 空格）和单引号标量（`''` 表示一个 `'`）；其余 YAML 语法这里不需要、也不
/// 假装支持——遇到就抛，绝不静默解析成错位的词表（错位一格整行全错）。
List<String> parsePpOcrCharacterDict(String yaml) {
  final List<String> lines = yaml.split('\n');
  final int start = lines.indexWhere(
    (String l) => l.trim() == 'character_dict:',
  );
  if (start < 0) {
    throw const FormatException('character_dict not found in inference.yml');
  }
  final List<String> chars = <String>[];
  for (int i = start + 1; i < lines.length; i++) {
    final String line = lines[i].replaceFirst(RegExp(r'\r$'), '');
    if (!line.startsWith('  - ')) {
      break;
    }
    chars.add(_yamlScalar(line.substring(4)));
  }
  if (chars.isEmpty) {
    throw const FormatException('character_dict is empty');
  }
  return chars;
}

String _yamlScalar(String raw) {
  if (raw.startsWith("'")) {
    if (raw.length < 2 || !raw.endsWith("'")) {
      throw FormatException('unterminated single-quoted scalar: $raw');
    }
    return raw.substring(1, raw.length - 1).replaceAll("''", "'");
  }
  if (raw.startsWith('"') || raw.startsWith('[') || raw.startsWith('{')) {
    throw FormatException('unsupported YAML scalar form: $raw');
  }
  return raw;
}

/// 从纯文本字典解析字符列表：一行一个字符，行尾 `\n` 或 `\r\n`。
///
/// 只剥行结束符，不 trim：字典里有本身就是空白的项（U+3000 全角空格）。文件以
/// 换行结尾时最后那段空串不是字典项；除此之外出现空行就抛——空行会让其后所有
/// 字符错位一格，绝不静默吞掉。
List<String> parsePlainTextCharacterDict(String text) {
  final List<String> lines = text.split('\n');
  if (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  final List<String> chars = <String>[];
  for (int i = 0; i < lines.length; i++) {
    final String raw = lines[i];
    final String line = raw.endsWith('\r')
        ? raw.substring(0, raw.length - 1)
        : raw;
    if (line.isEmpty) {
      throw FormatException('empty entry at line ${i + 1} of character dict');
    }
    chars.add(line);
  }
  if (chars.isEmpty) {
    throw const FormatException('character dict is empty');
  }
  return chars;
}

/// rec 字典文件的格式。由模型清单显式指定，不看文件内容猜。
enum PpOcrCharacterDictFormat {
  /// PaddleX `inference.yml` 里的 `character_dict`（[parsePpOcrCharacterDict]）。
  paddleYaml,

  /// 一行一个字符的纯文本（[parsePlainTextCharacterDict]）。
  plainText,
}

/// 按 [format] 解析字典文件内容。
List<String> parseCharacterDict(
  String content,
  PpOcrCharacterDictFormat format,
) => switch (format) {
  PpOcrCharacterDictFormat.paddleYaml => parsePpOcrCharacterDict(content),
  PpOcrCharacterDictFormat.plainText => parsePlainTextCharacterDict(content),
};

/// CTC 词表：blank + 字典 + 空格。
List<String> buildPpOcrCtcVocab(List<String> characterDict) => <String>[
  '',
  ...characterDict,
  ' ',
];

/// 交给识别器的行图尺寸：[image]（给了 [crop] 就是那一块），[rotateCcw90] 时宽高对调。
({int width, int height}) ppRecLineSize(
  img.Image image, {
  OcrCropBounds? crop,
  bool rotateCcw90 = false,
}) {
  final int width = crop?.width ?? image.width;
  final int height = crop?.height ?? image.height;
  return rotateCcw90
      ? (width: height, height: width)
      : (width: width, height: height);
}

/// 行图 → [1,3,48,W] BGR CHW float32；返回张量与 W。
///
/// 行图是 [image]（给了 [crop] 就只取那一块）；[rotateCcw90] 时先逆时针转 90°（竖排列图
/// 转成横行）。
({Float32List data, int width}) ppRecPreprocess(
  img.Image image, {
  OcrCropBounds? crop,
  bool rotateCcw90 = false,
}) {
  final int scaledW = _ppRecScaledWidth(
    ppRecLineSize(image, crop: crop, rotateCcw90: rotateCcw90),
  );
  final int inputW = math.max(kPpRecMinWidth, scaledW);
  // 填充区（x ≥ scaledW）保持 0。
  final Float32List chw = imageToChw(
    image,
    crop: crop,
    rotateCcw90: rotateCcw90,
    width: scaledW,
    height: kPpRecHeight,
    interpolation: img.Interpolation.linear,
    planeWidth: inputW,
    bgr: true,
    mean: const <double>[0.5, 0.5, 0.5],
    std: const <double>[0.5, 0.5, 0.5],
  );
  return (data: chw, width: inputW);
}

int _ppRecScaledWidth(({int width, int height}) line) =>
    math.max(1, (kPpRecHeight * line.width / line.height).ceil());

int _ppRecContentWidth(({int width, int height}) line, int inputWidth) =>
    math.min(inputWidth, _ppRecScaledWidth(line));

/// CTC 贪心解码：[logits] 为 [T, V] 行主序。
String ctcGreedyDecode(
  Float32List logits,
  int frames,
  int vocabSize,
  List<String> vocab,
) => ctcGreedyDecodeScored(logits, frames, vocabSize, vocab).text;

/// CTC 贪心解码，顺带给出各吐字帧 softmax 概率的最小值。
///
/// 只对**吐字的帧**额外扫一遍词表求分母（每行十来帧），不像
/// [PpOcrLineRecognizer.recognizeLineDetailed] 那样逐帧扫——热路径成本几乎不变。
/// 一个字都没吐出时置信度为 null。文字与 [ctcGreedyDecode] 逐字相同。
({String text, double? confidence}) ctcGreedyDecodeScored(
  Float32List logits,
  int frames,
  int vocabSize,
  List<String> vocab,
) => _ctcGreedyDecodeRuns(logits, frames, vocabSize, vocab);

/// [ctcGreedyDecodeScored] 加每个吐字 token 在原行图上的近似横向区间
/// （[OcrLineToken]，UTF-16 区间对齐返回的 `text`）。
///
/// 帧 → 像素的换算与 [PpOcrLineRecognizer.recognizeLineDetailed] 同一口径：帧
/// 区间按 [inputWidth] 等分，代表中心落在右侧填充里的 token 没有位置。只多记
/// 每个 run 的起止帧，不多扫词表——热路径成本与 [ctcGreedyDecodeScored] 相同，
/// 文字逐字相同。
({String text, double? confidence, List<OcrLineToken> tokens})
ctcGreedyDecodePositioned(
  Float32List logits,
  int frames,
  int vocabSize,
  List<String> vocab, {
  required int lineWidth,
  required int contentWidth,
  required int inputWidth,
}) {
  final List<OcrLineToken> tokens = <OcrLineToken>[];
  final ({String text, double? confidence}) decoded = _ctcGreedyDecodeRuns(
    logits,
    frames,
    vocabSize,
    vocab,
    onRun: (int start, int end, int frameStart, int frameEnd) {
      final double inputLeft = frameStart / frames * inputWidth;
      final double inputRight = frameEnd / frames * inputWidth;
      final double validRight = math.min(contentWidth.toDouble(), inputRight);
      final double center = (inputLeft + inputRight) / 2;
      final bool hasPosition =
          contentWidth > 0 &&
          center >= 0 &&
          center < contentWidth &&
          validRight > inputLeft;
      tokens.add(
        OcrLineToken(
          start: start,
          end: end,
          left: hasPosition ? inputLeft / contentWidth * lineWidth : null,
          right: hasPosition ? validRight / contentWidth * lineWidth : null,
        ),
      );
    },
  );
  return (text: decoded.text, confidence: decoded.confidence, tokens: tokens);
}

/// 贪心 CTC 的唯一实现（原生 `ffc_ocr_ctc_greedy`）：逐帧 argmax、合并相邻重复、去 blank；
/// [onRun] 在每个吐字 run 结束时给出它在输出文本里的 UTF-16 区间与起止帧（止帧不含）。
/// 置信度取各 run 首帧置信度的最小值（只在吐字帧上算 softmax 分母）。
({String text, double? confidence}) _ctcGreedyDecodeRuns(
  Float32List logits,
  int frames,
  int vocabSize,
  List<String> vocab, {
  void Function(int start, int end, int frameStart, int frameEnd)? onRun,
}) {
  assert(logits.length == frames * vocabSize);
  final List<FfcCtcRun> runs = FushiComputeOcr.instance.ctcGreedy(
    logits,
    frames,
    vocabSize,
    detailed: false,
  )!;
  final StringBuffer out = StringBuffer();
  double? minConfidence;
  for (final FfcCtcRun run in runs) {
    final int start = out.length;
    out.write(vocab[run.token]);
    final double confidence = run.firstConfidence;
    if (minConfidence == null || confidence < minConfidence) {
      minConfidence = confidence;
    }
    onRun?.call(start, out.length, run.frameStart, run.frameEnd);
  }
  return (text: out.toString(), confidence: minConfidence);
}

/// One non-blank CTC run from a PP-OCR recognition output.
///
/// [left], [right], and [centerX] are approximate positions in the original
/// line image.  They describe the receptive-field interval of the argmax
/// frames, not a glyph bounding box.  A token whose run is entirely in the
/// right padding has no position ([hasPosition] is false), but remains in the
/// decoded text for compatibility with the ordinary CTC output.
class PpOcrCtcToken {
  const PpOcrCtcToken({
    required this.tokenId,
    required this.text,
    required this.frameStart,
    required this.frameEndExclusive,
    required this.inputLeft,
    required this.inputRight,
    required this.left,
    required this.right,
    required this.confidence,
  });

  /// Index in the CTC vocabulary, including blank at index 0.
  final int tokenId;

  /// Vocabulary text for this CTC token.
  final String text;

  /// Consecutive argmax frame run, with [frameStart] inclusive and
  /// [frameEndExclusive] exclusive.  Blank-separated repeated characters are
  /// represented by separate token objects.
  final int frameStart;
  final int frameEndExclusive;

  /// Approximate interval in the model input's horizontal coordinate system,
  /// including any right padding.
  final double inputLeft;
  final double inputRight;

  /// Approximate interval in the original line image.  Both are null when the
  /// argmax run lies entirely in right padding.
  final double? left;
  final double? right;

  /// Mean argmax probability over the frames in this run.
  final double confidence;

  bool get hasPosition => left != null && right != null;

  double? get centerX {
    final double? tokenLeft = left;
    final double? tokenRight = right;
    if (tokenLeft == null || tokenRight == null) return null;
    return (tokenLeft + tokenRight) / 2;
  }
}

/// Detailed greedy CTC output for one PP-OCR line.
class PpOcrLineRecognition {
  PpOcrLineRecognition({
    required this.text,
    required List<PpOcrCtcToken> tokens,
    required this.lineWidth,
    required this.lineHeight,
    required this.contentWidth,
    required this.inputWidth,
  }) : tokens = List<PpOcrCtcToken>.unmodifiable(tokens);

  const PpOcrLineRecognition.empty()
    : text = '',
      tokens = const <PpOcrCtcToken>[],
      lineWidth = 0,
      lineHeight = 0,
      contentWidth = 0,
      inputWidth = 0;

  /// The same text returned by [PpOcrLineRecognizer.recognizeLine].
  final String text;
  final List<PpOcrCtcToken> tokens;

  /// Original line image dimensions and the two horizontal preprocessing
  /// widths.  [contentWidth] excludes right padding; [inputWidth] includes it.
  final int lineWidth;
  final int lineHeight;
  final int contentWidth;
  final int inputWidth;
}

/// [PpOcrLineRecognition] 的 token 换成带 UTF-16 区间的 [OcrLineToken]
/// （token 按序拼起来就是 `text`）。
List<OcrLineToken> ocrLineTokensOf(PpOcrLineRecognition recognition) {
  final List<OcrLineToken> tokens = <OcrLineToken>[];
  int offset = 0;
  for (final PpOcrCtcToken token in recognition.tokens) {
    final int end = offset + token.text.length;
    tokens.add(
      OcrLineToken(
        start: offset,
        end: end,
        left: token.left,
        right: token.right,
      ),
    );
    offset = end;
  }
  return tokens;
}

class _PpOcrDecodedOutput {
  _PpOcrDecodedOutput(this.text, this.tokens);

  final String text;
  final List<PpOcrCtcToken> tokens;
}

_PpOcrDecodedOutput _decodePpOcrDetailed({
  required Float32List data,
  required int frames,
  required int vocabSize,
  required List<String> vocab,
  required int lineWidth,
  required int contentWidth,
  required int inputWidth,
}) {
  // 详细口径要求整个张量都是有限值（原生里查，查不过返回 null）。
  final List<FfcCtcRun>? runs = FushiComputeOcr.instance.ctcGreedy(
    data,
    frames,
    vocabSize,
    detailed: true,
  );
  if (runs == null) {
    throw StateError('PP-OCR rec output data contains a non-finite value');
  }
  final StringBuffer text = StringBuffer();
  final List<PpOcrCtcToken> tokens = <PpOcrCtcToken>[];
  for (final FfcCtcRun run in runs) {
    final int tokenId = run.token;
    final double inputLeft = run.frameStart / frames * inputWidth;
    final double inputRight = run.frameEnd / frames * inputWidth;
    final double validInputLeft = math.max(0.0, inputLeft);
    final double validInputRight = math.min(
      contentWidth.toDouble(),
      inputRight,
    );
    final double inputCenter = (inputLeft + inputRight) / 2;
    // A run whose representative frame center is in right padding is still
    // decoded for text compatibility, but is not a usable calibration anchor.
    final bool hasPosition =
        inputCenter >= 0 &&
        inputCenter < contentWidth &&
        validInputRight > validInputLeft;
    tokens.add(
      PpOcrCtcToken(
        tokenId: tokenId,
        text: vocab[tokenId],
        frameStart: run.frameStart,
        frameEndExclusive: run.frameEnd,
        inputLeft: inputLeft,
        inputRight: inputRight,
        left: hasPosition ? validInputLeft / contentWidth * lineWidth : null,
        right: hasPosition ? validInputRight / contentWidth * lineWidth : null,
        // Mean argmax probability over the run's frames.
        confidence: run.meanConfidence,
      ),
    );
    text.write(vocab[tokenId]);
  }
  return _PpOcrDecodedOutput(text.toString(), tokens);
}

({Float32List data, int frames, int vocabSize}) _validatePpOcrOutput(
  OcrTensor tensor,
  int expectedVocabSize,
) {
  final List<int> shape = tensor.shape;
  if (shape.length != 3 || shape[0] != 1) {
    throw StateError(
      'PP-OCR rec invalid output shape: $shape; expected [1,T,V]',
    );
  }
  final int frames = shape[1];
  final int vocabSize = shape[2];
  if (frames <= 0 || vocabSize <= 0) {
    throw StateError(
      'PP-OCR rec invalid output shape: $shape; T and V must be positive',
    );
  }
  if (vocabSize != expectedVocabSize) {
    throw StateError(
      'PP-OCR rec vocab mismatch: model $vocabSize vs dict '
      '$expectedVocabSize',
    );
  }
  final Float32List? data = tensor.floatData;
  if (data == null) {
    throw StateError('PP-OCR rec output data is missing or not float32');
  }
  final int expectedLength = frames * vocabSize;
  if (data.length != expectedLength) {
    throw StateError(
      'PP-OCR rec output data length mismatch: got ${data.length}, '
      'expected $expectedLength for shape $shape',
    );
  }
  // 非有限值由 [_decodePpOcrDetailed] 在原生里查（同一条 StateError）。
  return (data: data, frames: frames, vocabSize: vocabSize);
}

/// [PpOcrLineRecognizer.recognizeLineDetailed] 前处理块的产物：输入张量与后处理
/// 要用的几个宽度（全是纯数据，可跨 isolate 传）。
typedef PpRecDetailedInput = ({
  Float32List data,
  int inputWidth,
  int contentWidth,
  int lineWidth,
  int lineHeight,
});

/// [PpOcrLineRecognizer.recognizeLineDetailed] 的前处理块（纯计算，不碰会话）。
/// 参数同 [ppRecPreprocess]；行图没有面积时返回 null（识别结果是
/// [PpOcrLineRecognition.empty]）。
PpRecDetailedInput? ppRecPrepareDetailed(
  img.Image image, {
  OcrCropBounds? crop,
  bool rotateCcw90 = false,
}) {
  final ({int width, int height}) line = ppRecLineSize(
    image,
    crop: crop,
    rotateCcw90: rotateCcw90,
  );
  if (line.width <= 0 || line.height <= 0) return null;
  final ({Float32List data, int width}) input = ppRecPreprocess(
    image,
    crop: crop,
    rotateCcw90: rotateCcw90,
  );
  return (
    data: input.data,
    inputWidth: input.width,
    contentWidth: _ppRecContentWidth(line, input.width),
    lineWidth: line.width,
    lineHeight: line.height,
  );
}

/// [PpOcrLineRecognizer.recognizeLineDetailed] 的后处理块（纯计算，不碰会话）：
/// 校验输出形状 / 词表 / 长度，再做详细 CTC 解码（逐帧置信度、有限值检查）。
PpOcrLineRecognition ppRecDecodeDetailed(
  OcrTensor logits,
  List<String> vocab, {
  required int lineWidth,
  required int lineHeight,
  required int contentWidth,
  required int inputWidth,
}) {
  final ({Float32List data, int frames, int vocabSize}) validated =
      _validatePpOcrOutput(logits, vocab.length);
  final _PpOcrDecodedOutput decoded = _decodePpOcrDetailed(
    data: validated.data,
    frames: validated.frames,
    vocabSize: validated.vocabSize,
    vocab: vocab,
    lineWidth: lineWidth,
    contentWidth: contentWidth,
    inputWidth: inputWidth,
  );
  return PpOcrLineRecognition(
    text: decoded.text,
    tokens: decoded.tokens,
    lineWidth: lineWidth,
    lineHeight: lineHeight,
    contentWidth: contentWidth,
    inputWidth: inputWidth,
  );
}

/// [PpOcrLineRecognizer.recognizeLinePositioned] 的结果：文字、置信度（同
/// [ctcGreedyDecodeScored]）与每个吐字 token 在行图上的近似横向区间。
class PpOcrPositionedLine {
  const PpOcrPositionedLine({
    required this.text,
    required this.confidence,
    required this.tokens,
  });

  final String text;
  final double? confidence;
  final List<OcrLineToken> tokens;
}

/// 行识别器：会话注入。
class PpOcrLineRecognizer {
  PpOcrLineRecognizer(
    this._session, {
    required this.vocab,
    this.inputName = 'x',
  });

  final OcrSession _session;

  /// [buildPpOcrCtcVocab] 的产物。
  final List<String> vocab;
  final String inputName;

  /// 识别一张已裁好的横排行图。
  ///
  /// 漫画 OCR（`routing_ocr_recognizer`）的热路径：单遍 argmax 的
  /// [ctcGreedyDecodeScored]（只在吐字帧上多算一个分母）。**不要**改成转调 [recognizeLineDetailed]——详细路径每帧
  /// 要扫整个词表求置信度、对整个输出张量做有限值检查，逐行解码成本约涨数倍，且
  /// 遇到非有限值会抛错（这里照常解码）。解出的文字两条路径一致。
  Future<String> recognizeLine(img.Image line) async =>
      (await recognizeLineScored(line)).text;

  /// [recognizeLine] 加置信度（见 [ctcGreedyDecodeScored]）：同一次推理、同一段
  /// 文字，只在吐字帧上多算一个 softmax 分母。
  Future<({String text, double? confidence})> recognizeLineScored(
    img.Image line,
  ) async {
    final PpOcrPositionedLine read = await recognizeLinePositioned(line);
    return (text: read.text, confidence: read.confidence);
  }

  /// [recognizeLineScored] 加每个字在行图上的近似横向位置
  /// （[ctcGreedyDecodePositioned]）：同一次推理、同一段文字、同样的解码成本。
  /// 漫画逐行识别用它给覆盖层出逐字命中格（`ocr_glyph_boxes.dart`）。
  ///
  /// 行图是 [image]（给了 [crop] 就只取那一块），[rotateCcw90] 时先逆时针转 90°；位置
  /// 按转好的行图算。
  Future<PpOcrPositionedLine> recognizeLinePositioned(
    img.Image image, {
    OcrCropBounds? crop,
    bool rotateCcw90 = false,
  }) async {
    final ({int width, int height}) line = ppRecLineSize(
      image,
      crop: crop,
      rotateCcw90: rotateCcw90,
    );
    if (line.width <= 0 || line.height <= 0) {
      return const PpOcrPositionedLine(
        text: '',
        confidence: null,
        tokens: <OcrLineToken>[],
      );
    }
    final ({Float32List data, int width}) input = ppRecPreprocess(
      image,
      crop: crop,
      rotateCcw90: rotateCcw90,
    );
    final Map<String, OcrTensor> outputs = await _session.run(
      <String, OcrTensor>{
        inputName: OcrTensor.float32(input.data, <int>[
          1,
          3,
          kPpRecHeight,
          input.width,
        ]),
      },
    );
    if (outputs.length != 1) {
      throw StateError(
        'PP-OCR rec expected 1 output, got ${outputs.keys.toList()}',
      );
    }
    final OcrTensor logits = outputs.values.single;
    final int vocabSize = logits.shape.last;
    final int frames = logits.shape[logits.shape.length - 2];
    if (vocabSize != vocab.length) {
      throw StateError(
        'PP-OCR rec vocab mismatch: model $vocabSize vs dict ${vocab.length}',
      );
    }
    final ({String text, double? confidence, List<OcrLineToken> tokens})
    decoded = ctcGreedyDecodePositioned(
      logits.floatData!,
      frames,
      vocabSize,
      vocab,
      lineWidth: line.width,
      contentWidth: _ppRecContentWidth(line, input.width),
      inputWidth: input.width,
    );
    return PpOcrPositionedLine(
      text: decoded.text,
      confidence: decoded.confidence,
      tokens: decoded.tokens,
    );
  }

  /// 识别一张已裁好的横排行图，并保留 CTC 非 blank token 的位置和置信度。
  ///
  /// 行图的取法同 [recognizeLinePositioned]，坐标是行图的像素坐标。位置是模型帧
  /// 感受野映射得到的近似横向范围，绝不是字形 bbox；右 padding 中的 token 仍保留在
  /// [text]，但 [PpOcrCtcToken.hasPosition] 为 false。
  ///
  /// 三块的组合：[ppRecPrepareDetailed]（纯前处理）→ [runRecognition]（只做推理）
  /// → [ppRecDecodeDetailed]（纯后处理）。两块纯计算不碰会话，可以挪到别的 isolate。
  Future<PpOcrLineRecognition> recognizeLineDetailed(
    img.Image image, {
    OcrCropBounds? crop,
    bool rotateCcw90 = false,
  }) async {
    final PpRecDetailedInput? input = ppRecPrepareDetailed(
      image,
      crop: crop,
      rotateCcw90: rotateCcw90,
    );
    if (input == null) return const PpOcrLineRecognition.empty();
    final OcrTensor logits = await runRecognition(
      input.data,
      inputWidth: input.inputWidth,
    );
    return ppRecDecodeDetailed(
      logits,
      vocab,
      lineWidth: input.lineWidth,
      lineHeight: input.lineHeight,
      contentWidth: input.contentWidth,
      inputWidth: input.inputWidth,
    );
  }

  /// 只做推理：[data] 是 [1,3,[kPpRecHeight],[inputWidth]] 的输入张量
  /// （[ppRecPrepareDetailed] / [ppRecPreprocess]），返回唯一的输出（逐帧 logits）。
  /// 输出个数不是 1、或输出的形状 / 词表维度 / 长度 / 元素类型不对时抛
  /// [StateError]——推理一返回就查（都是 O(1) 的元数据检查），不推迟到后处理：
  /// 逐行推理、批量后处理的调用方（校准 OCR）要在第一行就停，而不是把剩下的行
  /// 全推理完才发现模型不对。逐元素的有限值检查仍在 [ppRecDecodeDetailed]。
  Future<OcrTensor> runRecognition(
    Float32List data, {
    required int inputWidth,
  }) async {
    final Map<String, OcrTensor> outputs = await _session.run(
      <String, OcrTensor>{
        inputName: OcrTensor.float32(data, <int>[
          1,
          3,
          kPpRecHeight,
          inputWidth,
        ]),
      },
    );
    if (outputs.length != 1) {
      throw StateError(
        'PP-OCR rec expected 1 output, got ${outputs.keys.toList()}',
      );
    }
    final OcrTensor logits = outputs.values.single;
    _validatePpOcrOutput(logits, vocab.length);
    return logits;
  }

  Future<void> close() => _session.close();
}
