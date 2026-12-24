/// 跨平台漫画分镜检测契约与后处理。
///
/// 算法层只使用 `image` 和共享 ONNX 抽象，模型文件、下载及平台执行器由
/// app 装配。模型契约是 RGB/CHW/640 输入、`[x1,y1,x2,y2,score,class]`
/// 输出（也兼容图内后处理的 `scores/labels/boxes` 三输出）。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/media/image_kernels.dart';
import 'package:fushi_engine/ocr/ocr_inference.dart';
import 'package:fushi_engine/ocr/text_detector.dart'
    show LetterboxTransform, computeLetterbox, kDetInputSize, rtdetrPreprocess;
import 'package:image/image.dart' as img;

const int kPanelClassId = 0;
const int kPanelTextClassId = 1;
const double kPanelConfidenceThreshold = 0.25;
const double kPanelNmsIouThreshold = 0.50;

enum PanelReadingDirection { rtl, ltr }

class PanelRect {
  const PanelRect({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    this.score = 1,
  });

  final double left;
  final double top;
  final double right;
  final double bottom;
  final double score;

  double get width => math.max(0, right - left);
  double get height => math.max(0, bottom - top);
  double get area => width * height;
  double get centerX => (left + right) / 2;
  double get centerY => (top + bottom) / 2;

  PanelRect clamp() => PanelRect(
    left: left.clamp(0.0, 1.0),
    top: top.clamp(0.0, 1.0),
    right: right.clamp(0.0, 1.0),
    bottom: bottom.clamp(0.0, 1.0),
    score: score,
  );

  double iou(PanelRect other) {
    final double overlapWidth = math.max(
      0,
      math.min(right, other.right) - math.max(left, other.left),
    );
    final double overlapHeight = math.max(
      0,
      math.min(bottom, other.bottom) - math.max(top, other.top),
    );
    final double intersection = overlapWidth * overlapHeight;
    final double union = area + other.area - intersection;
    return union <= 0 ? 0 : intersection / union;
  }

  Map<String, double> toJson() => <String, double>{
    'left': left,
    'top': top,
    'right': right,
    'bottom': bottom,
    'score': score,
  };
}

class PanelTextBox {
  const PanelTextBox({required this.rect, required this.score});

  final PanelRect rect;
  final double score;
}

enum PanelDetectionStatus { ready, empty, unavailable, failed }

class PanelDetectionResult {
  const PanelDetectionResult({
    required this.status,
    required this.panels,
    this.textBoxes = const <PanelTextBox>[],
    this.error,
    this.retryable = false,
  });

  const PanelDetectionResult.unavailable([String? error])
    : this(
        status: PanelDetectionStatus.unavailable,
        panels: const <PanelRect>[],
        error: error,
      );

  final PanelDetectionStatus status;
  final List<PanelRect> panels;
  final List<PanelTextBox> textBoxes;
  final String? error;

  /// 这次失败来自抛错（读页 / 预处理 / 推理途中的异常），不是页本身的确定结论；
  /// 任何一层缓存都不能留它，下一次请求要重试（gap-mangamisc-7）。解码失败
  /// （[PanelDetector.detectPrepared] 的 prepare 返回 null）同一页再试也一样，照常缓存。
  final bool retryable;

  bool get usable => status == PanelDetectionStatus.ready && panels.isNotEmpty;
}

/// 一页已经完成「解码 + letterbox + 归一化」的检测输入。
///
/// 这一步是纯 Dart 的同步大循环（整页 JPEG 解码 + 640×640 重采样），一张
/// 2000×3000 的漫画页在移动端要数百毫秒。它被单独拆出来，就是为了让调用方能
/// 把它整体丢进后台 isolate：跨 isolate 送回来的是这里的 ~4.9 MB
/// `Float32List`，而不是解码出来的 24 MB `img.Image`。
class PreprocessedPanelPage {
  const PreprocessedPanelPage({required this.input, required this.transform});

  /// RGB/CHW、`[1,3,kDetInputSize,kDetInputSize]` 的模型输入。
  final Float32List input;

  /// 把模型坐标映射回原页所需的 letterbox 变换。
  final LetterboxTransform transform;
}

/// 同步预处理一张已解码的页面。
PreprocessedPanelPage preprocessPanelImage(img.Image page) {
  final LetterboxTransform transform = computeLetterbox(
    page.width,
    page.height,
  );
  return PreprocessedPanelPage(
    input: rtdetrPreprocess(page, transform),
    transform: transform,
  );
}

/// 顶层纯函数：编码字节 → 检测输入，可直接交给 `compute` / `Isolate.run`。
///
/// 解码失败（格式不认、文件截断）返回 null，由调用方转成 failed 结果；不做 IO。
/// 原生解码对认不出的字节本来就回 null、不抛：这里不另设兜底，原生库加载失败
/// （硬依赖）原样上抛，不被说成「这页解不开」（BUG-5813）。
PreprocessedPanelPage? preprocessPanelPageBytes(Uint8List bytes) {
  // 原生解码，已按 EXIF 方向转正。
  final img.Image? decoded = decodeImageNative(bytes);
  if (decoded == null) return null;
  return preprocessPanelImage(decoded);
}

abstract interface class PanelDetector {
  /// 便利入口：页面已经解码在当前 isolate 里时用。生产路径请用
  /// [detectPrepared]，否则解码与预处理会落在 UI isolate 上。
  Future<PanelDetectionResult> detect(
    img.Image page, {
    required String pageKey,
    required PanelReadingDirection direction,
  });

  /// 与 [detect] 的唯一区别：预处理由调用方提供，并且**只在缓存未命中时**才会
  /// 被调用——调用方因此可以把 [prepare] 整个丢进后台 isolate，而缓存命中的翻
  /// 页一次解码都不做。[prepare] 返回 null 视为解码失败。
  Future<PanelDetectionResult> detectPrepared({
    required String pageKey,
    required PanelReadingDirection direction,
    required Future<PreprocessedPanelPage?> Function() prepare,
  });

  /// 释放底层推理 session。宿主页面 dispose 时必须调：ONNX session 每本书新建
  /// 一个（模型 9 MB 级），不关就是每开一本书泄漏一份。
  Future<void> close();
}

/// 宿主页面持有的那一个 [PanelDetector] 的所有权槽（gap-mangamisc-7）。
///
/// 建 detector 要先对模型整份算 sha256 再建 ONNX session，是秒级的异步工作。翻页
/// 预热、按键翻分镜、制卡裁切会同时要它：没有在途去重时每个调用方各建一份，后
/// 落地的覆盖先落地的，被覆盖的那份 session 永远不关。这里只让第一个调用方真正
/// 建，其余等同一个 Future；槽关闭后才落地的 detector 当场关掉，不交给任何人。
class PanelDetectorSlot {
  PanelDetector? _current;
  Future<PanelDetector?>? _pending;
  bool _closed = false;

  /// 已建好的 detector；还没建 / 建失败 / 已关闭时为 null。
  PanelDetector? get current => _current;

  /// 已有就直接给；正在建就等同一个；否则用 [create] 建一个。[create] 返回 null
  /// （模型不可用）不占槽，下次调用会再建；抛错原样传给所有等待者，同样不占槽。
  /// 槽已关闭时返回 null。
  Future<PanelDetector?> obtain(Future<PanelDetector?> Function() create) {
    if (_closed) return Future<PanelDetector?>.value();
    final PanelDetector? existing = _current;
    if (existing != null) return Future<PanelDetector?>.value(existing);
    final Future<PanelDetector?>? pending = _pending;
    if (pending != null) return pending;
    final Future<PanelDetector?> created = _create(create);
    _pending = created;
    created.whenComplete(() {
      if (identical(_pending, created)) _pending = null;
    }).ignore();
    return created;
  }

  Future<PanelDetector?> _create(
    Future<PanelDetector?> Function() create,
  ) async {
    final PanelDetector? detector = await create();
    if (_closed) {
      await detector?.close();
      return null;
    }
    _current = detector;
    return detector;
  }

  /// 关闭槽并释放已建好的 detector；在途的那个落地后由 [obtain] 的建造段关掉。
  Future<void> close() async {
    _closed = true;
    final PanelDetector? detector = _current;
    _current = null;
    await detector?.close();
  }
}

/// 先按置信度执行贪心 NMS，再将结果分行（原生 `ffc_ocr_order_panels`：夹进 [0, 1]、去零
/// 面积、NMS、按中心 y 分行、行内按阅读方向排序）。
List<PanelRect> orderPanelRects(
  Iterable<PanelRect> input, {
  required PanelReadingDirection direction,
}) {
  final List<PanelRect> rects = input.toList();
  final List<int> order = FushiComputeOcr.instance.orderPanels(
    <({double left, double top, double right, double bottom, double score})>[
      for (final PanelRect r in rects)
        (
          left: r.left,
          top: r.top,
          right: r.right,
          bottom: r.bottom,
          score: r.score,
        ),
    ],
    iouThreshold: kPanelNmsIouThreshold,
    rtl: direction == PanelReadingDirection.rtl,
  );
  return List<PanelRect>.unmodifiable(<PanelRect>[
    for (final int i in order) rects[i].clamp(),
  ]);
}

/// 将覆盖大部分页面的单框拆成非重叠阅读锚点。
List<PanelRect> splitLargePanel(
  PanelRect panel,
  Iterable<PanelTextBox> textBoxes, {
  required PanelReadingDirection direction,
}) {
  final PanelRect bounded = panel.clamp();
  if (bounded.area <= 0.75) return <PanelRect>[bounded];
  final List<PanelTextBox> inside = textBoxes
      .map(
        (PanelTextBox box) =>
            PanelTextBox(rect: box.rect.clamp(), score: box.score),
      )
      .where((PanelTextBox box) {
        final PanelRect rect = box.rect;
        return rect.area > 0 &&
            rect.centerX >= bounded.left &&
            rect.centerX <= bounded.right &&
            rect.centerY >= bounded.top &&
            rect.centerY <= bounded.bottom;
      })
      .toList();
  if (inside.length < 2) return <PanelRect>[bounded];

  final List<List<PanelTextBox>> rows = <List<PanelTextBox>>[];
  inside.sort(
    (PanelTextBox a, PanelTextBox b) =>
        a.rect.centerY.compareTo(b.rect.centerY),
  );
  for (final PanelTextBox box in inside) {
    List<PanelTextBox>? row;
    for (final List<PanelTextBox> candidate in rows) {
      final double tolerance = math.max(0.025, box.rect.height * 0.75);
      if ((candidate.first.rect.centerY - box.rect.centerY).abs() <=
          tolerance) {
        row = candidate;
        break;
      }
    }
    if (row == null) {
      row = <PanelTextBox>[];
      rows.add(row);
    }
    row.add(box);
  }
  if (rows.length >= 2) {
    rows.sort(
      (List<PanelTextBox> a, List<PanelTextBox> b) =>
          _rowCenter(a).compareTo(_rowCenter(b)),
    );
    final List<PanelRect> strips = <PanelRect>[];
    for (int i = 0; i < rows.length; i++) {
      final double current = _rowCenter(rows[i]);
      final double previous = i == 0
          ? bounded.top
          : (_rowCenter(rows[i - 1]) + current) / 2;
      final double next = i + 1 == rows.length
          ? bounded.bottom
          : (current + _rowCenter(rows[i + 1])) / 2;
      if (next - previous > 0.01) {
        strips.add(
          PanelRect(
            left: bounded.left,
            top: previous,
            right: bounded.right,
            bottom: next,
            score: bounded.score,
          ),
        );
      }
    }
    return strips.length >= 2 ? strips : <PanelRect>[bounded];
  }

  // 列边界一律按 x 升序算（相邻两个中心的中点），阅读方向只决定输出顺序。
  inside.sort(
    (PanelTextBox a, PanelTextBox b) =>
        a.rect.centerX.compareTo(b.rect.centerX),
  );
  final List<PanelRect> columns = <PanelRect>[];
  for (int i = 0; i < inside.length; i++) {
    final double current = inside[i].rect.centerX;
    final double previous = i == 0
        ? bounded.left
        : (inside[i - 1].rect.centerX + current) / 2;
    final double next = i + 1 == inside.length
        ? bounded.right
        : (current + inside[i + 1].rect.centerX) / 2;
    if (next - previous > 0.01) {
      columns.add(
        PanelRect(
          left: previous,
          top: bounded.top,
          right: next,
          bottom: bounded.bottom,
          score: bounded.score,
        ),
      );
    }
  }
  if (columns.length < 2) return <PanelRect>[bounded];
  return direction == PanelReadingDirection.rtl
      ? columns.reversed.toList()
      : columns;
}

double _rowCenter(List<PanelTextBox> row) =>
    row
        .map((PanelTextBox box) => box.rect.centerY)
        .reduce((double a, double b) => a + b) /
    row.length;

/// 分镜模型的图像输入名。
const String kPanelModelInputName = 'images';

class OnnxPanelDetector implements PanelDetector {
  OnnxPanelDetector(
    this._session, {
    this.inputName = kPanelModelInputName,
    this.outputName,
    this.scoreThreshold = kPanelConfidenceThreshold,
    this.modelRevision = 'unknown',
    this.cropParameters = 'none',
    PanelDetectionCache? cache,
  }) : _cache = cache ?? PanelDetectionCache();

  final OcrSession _session;
  final String inputName;
  final String? outputName;
  final double scoreThreshold;
  final String modelRevision;

  /// Crop/viewport parameters are part of the cache identity even though the
  /// current detector uses the complete page. Future callers can therefore
  /// safely reuse one detector when a crop-aware preprocessor is added.
  final String cropParameters;
  final PanelDetectionCache _cache;
  Future<void> _serial = Future<void>.value();

  @override
  Future<PanelDetectionResult> detect(
    img.Image page, {
    required String pageKey,
    required PanelReadingDirection direction,
  }) => detectPrepared(
    pageKey: pageKey,
    direction: direction,
    prepare: () async => preprocessPanelImage(page),
  );

  @override
  Future<PanelDetectionResult> detectPrepared({
    required String pageKey,
    required PanelReadingDirection direction,
    required Future<PreprocessedPanelPage?> Function() prepare,
  }) {
    final String key =
        '$pageKey|$modelRevision|${direction.name}|$cropParameters|640x640';
    final PanelDetectionResult? cached = _cache.read(key);
    if (cached != null) return Future<PanelDetectionResult>.value(cached);
    // 串行队列只传「上一次结束了」：每次占一个只会正常完成的 [done]，失败只交给等 [result] 的
    // 调用方，不在队列上另挂一个吞掉失败的处理函数。
    final Future<void> previous = _serial;
    final Completer<void> done = Completer<void>();
    _serial = done.future;
    final Future<PanelDetectionResult> result = previous.then((_) async {
      try {
        final PanelDetectionResult? again = _cache.read(key);
        if (again != null) return again;
        final PanelDetectionResult computed = await _detectUnlocked(
          prepare,
          direction,
        );
        if (!computed.retryable) _cache.write(key, computed);
        return computed;
      } finally {
        done.complete();
      }
    });
    return result;
  }

  Future<PanelDetectionResult> _detectUnlocked(
    Future<PreprocessedPanelPage?> Function() prepare,
    PanelReadingDirection direction,
  ) async {
    try {
      final PreprocessedPanelPage? prepared = await prepare();
      if (prepared == null) {
        return const PanelDetectionResult(
          status: PanelDetectionStatus.failed,
          panels: <PanelRect>[],
          error: 'image decode failed',
        );
      }
      final Map<String, OcrTensor> outputs = await _session.run(
        <String, OcrTensor>{
          inputName: OcrTensor.float32(prepared.input, const <int>[
            1,
            3,
            kDetInputSize,
            kDetInputSize,
          ]),
        },
      );
      final List<_PanelDetection> detections;
      try {
        detections = _decode(outputs, prepared.transform);
      } on FormatException catch (error) {
        // 模型输出形状与约定不符：同一个模型对哪一页都一样，是确定结论，照常缓存，
        // 不当成读页 / 推理途中的暂时失败去每页重试。
        return PanelDetectionResult(
          status: PanelDetectionStatus.failed,
          panels: const <PanelRect>[],
          error: '$error',
        );
      }
      final List<PanelRect> rawPanels = <PanelRect>[];
      final List<PanelTextBox> text = <PanelTextBox>[];
      for (final _PanelDetection detection in detections) {
        if (detection.classId == kPanelClassId) {
          rawPanels.add(detection.rect.copyWith(score: detection.score));
        } else if (detection.classId == kPanelTextClassId) {
          text.add(
            PanelTextBox(
              rect: detection.rect.copyWith(score: detection.score),
              score: detection.score,
            ),
          );
        }
      }
      final List<PanelRect> expanded = <PanelRect>[];
      for (final PanelRect panel in orderPanelRects(
        rawPanels,
        direction: direction,
      )) {
        expanded.addAll(splitLargePanel(panel, text, direction: direction));
      }
      final List<PanelRect> ordered = orderPanelRects(
        expanded,
        direction: direction,
      );
      return PanelDetectionResult(
        status: ordered.isEmpty
            ? PanelDetectionStatus.empty
            : PanelDetectionStatus.ready,
        panels: ordered,
        textBoxes: List<PanelTextBox>.unmodifiable(text),
      );
    } on Exception catch (error) {
      return PanelDetectionResult(
        status: PanelDetectionStatus.failed,
        panels: const <PanelRect>[],
        error: '$error',
        retryable: true,
      );
    }
  }

  List<_PanelDetection> _decode(
    Map<String, OcrTensor> outputs,
    LetterboxTransform transform,
  ) {
    final OcrTensor? scores = outputs['scores'];
    final OcrTensor? labels = outputs['labels'];
    final OcrTensor? boxes = outputs['boxes'];
    if (scores != null && labels != null && boxes != null) {
      final List<num>? scoreData = scores.floatData;
      final List<num>? labelData =
          labels.floatData ?? labels.intData ?? labels.int32Data;
      final Float32List? boxData = boxes.floatData;
      if (scoreData == null ||
          labelData == null ||
          boxData == null ||
          scoreData.length != labelData.length ||
          boxData.length != scoreData.length * 4) {
        throw const FormatException('invalid processed panel output shape');
      }
      return <_PanelDetection>[
        for (int i = 0; i < scoreData.length; i++)
          if (scoreData[i].toDouble() >= scoreThreshold)
            _PanelDetection(
              rect: _toNormalizedRect(boxData, i * 4, transform),
              score: scoreData[i].toDouble(),
              classId: labelData[i].round(),
            ),
      ];
    }
    final OcrTensor? tensor = outputName == null
        ? (outputs['output0'] ??
              (outputs.isEmpty ? null : outputs.values.first))
        : outputs[outputName!];
    final Float32List? values = tensor?.floatData;
    if (values == null || tensor == null || !_isNx6Shape(tensor.shape)) {
      throw const FormatException(
        'panel detector output must contain Nx6 float values',
      );
    }
    return <_PanelDetection>[
      for (int offset = 0; offset < values.length; offset += 6)
        if (values[offset + 4] >= scoreThreshold)
          _PanelDetection(
            rect: _toNormalizedRect(values, offset, transform),
            score: values[offset + 4],
            classId: values[offset + 5].round(),
          ),
    ];
  }

  bool _isNx6Shape(List<int> shape) =>
      (shape.length == 2 && shape[1] == 6) ||
      (shape.length == 3 && shape[0] == 1 && shape[2] == 6);

  PanelRect _toNormalizedRect(
    Float32List values,
    int offset,
    LetterboxTransform transform,
  ) {
    final double x1 = values[offset];
    final double y1 = values[offset + 1];
    final double x2 = values[offset + 2];
    final double y2 = values[offset + 3];
    final bool normalized = <double>[
      x1,
      y1,
      x2,
      y2,
    ].every((double value) => value.abs() <= 1.0);
    final double scaleX = normalized
        ? 1
        : transform.srcWidth / transform.dstWidth;
    final double scaleY = normalized
        ? 1
        : transform.srcHeight / transform.dstHeight;
    return PanelRect(
      left: normalized ? x1 : x1 * scaleX / transform.srcWidth,
      top: normalized ? y1 : y1 * scaleY / transform.srcHeight,
      right: normalized ? x2 : x2 * scaleX / transform.srcWidth,
      bottom: normalized ? y2 : y2 * scaleY / transform.srcHeight,
    ).clamp();
  }

  @override
  Future<void> close() => _session.close();
}

class _PanelDetection {
  const _PanelDetection({
    required this.rect,
    required this.score,
    required this.classId,
  });
  final PanelRect rect;
  final double score;
  final int classId;
}

extension on PanelRect {
  PanelRect copyWith({double? score}) => PanelRect(
    left: left,
    top: top,
    right: right,
    bottom: bottom,
    score: score ?? this.score,
  );
}

class PanelDetectionCache {
  PanelDetectionCache({this.capacity = 32}) : assert(capacity > 0);
  final int capacity;
  final Map<String, PanelDetectionResult> _entries =
      <String, PanelDetectionResult>{};

  PanelDetectionResult? read(String key) {
    final PanelDetectionResult? result = _entries.remove(key);
    if (result != null) _entries[key] = result;
    return result;
  }

  void write(String key, PanelDetectionResult value) {
    _entries.remove(key);
    _entries[key] = value;
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
  }

  void clear() => _entries.clear();
}
