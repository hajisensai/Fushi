import CoreText
import FlutterMacOS
import Foundation

/// ASS 字幕「作者字体缺失」时的系统回退查询：`app.fushi.reader/subtitle_font_fallback`
/// 的 macOS 实现（拍板台 design-ass-font-fallback-mac-linux；Windows DirectWrite 版见
/// `windows/runner/subtitle_font_fallback.h`，Linux fontconfig 版见
/// `linux/runner/subtitle_font_fallback.h`，三端同一契约 `resolveFallbackFaces`）。
///
/// 照 libass 的 CoreText 字体提供者（`ass_coretext.c::get_fallback`）+
/// `ass_fontselect.c` / `ass_font.c` 实现，让 Fushi 自绘字幕选到的回退字体、字重与
/// 同机 mpv（libass）一致：
///
/// 1. get_fallback(请求族名, 码位)：`CTFontCreateWithName(请求族名)` 当基底，把码位
///    按 UTF-32LE 建成 CFString，`CTFontCreateForString(基底, 串, CFRange(0, 1))` 取
///    CoreText 级联给的字体，返回它的 `CTFontCopyFamilyName`。走到这一步时作者字体
///    按定义不存在，CoreText 对任何不存在的名字给的是同一个替身，所以这里用一个
///    必然不存在的名字建基底，与「作者点名的某个缺失字体」逐字等价。
/// 2. ASS_Font 的第一个 face 码位是 0；之后每个字形先按加入顺序在已有 face 里查
///    cmap，都没有才对这个码位 get_fallback 并追加新 face。
/// 3. select_font 在 CoreText 族名（libass 的 extended_family）相同的全部面里按
///    `font_attributes_similarity` 取最像的（ASS Bold=0 → 400，Bold=1 → 700）；面的
///    字重 / 斜体 / 粗体标志由 FreeType 从字体表读（`ass_face_get_weight` /
///    `ass_face_get_style_flags`），这里读同一张 OS/2 / head 表。
///
/// Skia（Flutter 的 CoreText 字体管理器）按 CoreText 族名 + 字重匹配，所以契约里的
/// `family` 与 `win32Family`（「libass get_fallback 返回的族名」一栏，名字沿用
/// Windows）在 macOS 上是同一个值。
final class FushiSubtitleFontFallback: FushiSubtitleFontFallbackMethodHandler {
  /// face 列表要跨调用保留（libass faces[] 语义），所以 handler 是进程级。
  private static let shared = FushiSubtitleFontFallback()
  private static var channel: FlutterMethodChannel?

  static func register(binaryMessenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: FushiChannelName.subtitleFontFallback,
      binaryMessenger: binaryMessenger)
    channel.setMethodCallHandler(
      FushiChannelMethod.SubtitleFontFallback.dispatch(to: shared))
    self.channel = channel
  }

  private let resolver = SubtitleFallbackResolver()

  /// 参数是按字幕文本出现顺序排的码位（Int32List），回
  /// `{faces: [{family, win32Family, regularWeight, boldWeight}, …], faceIndexes: Int32List}`。
  /// 主线程同步跑：一条字幕轨的去重码位一次性送来，实际级联查询次数等于新加 face
  /// 的个数，毫秒级。
  func subtitleFontFallbackResolveFallbackFaces(
    _ call: FlutterMethodCall, result: @escaping FlutterResult
  ) {
    guard let typed = call.arguments as? FlutterStandardTypedData,
      typed.type == .int32
    else {
      result(
        FlutterError(
          code: "bad-args", message: "expected Int32List of code points",
          details: nil))
      return
    }
    var raw = [Int32](repeating: 0, count: typed.data.count / 4)
    _ = raw.withUnsafeMutableBytes { typed.data.copyBytes(to: $0) }
    let codepoints = raw.map { $0 < 0 ? UInt32(0) : UInt32($0) }
    let indexes = resolver.resolve(codepoints)

    let faces: [[String: Any]] = resolver.faces.map { face in
      [
        "family": face.family,
        "win32Family": face.libassFamily,
        "regularWeight": face.regularWeight,
        "boldWeight": face.boldWeight,
      ]
    }
    let faceIndexes = indexes.map { Int32($0) }
    let indexData = faceIndexes.withUnsafeBufferPointer { Data(buffer: $0) }
    result([
      "faces": faces,
      "faceIndexes": FlutterStandardTypedData(int32: indexData),
    ])
  }
}

/// 一个候选面在 libass 匹配里需要的属性。
struct SubtitleFaceTraits {
  var weight: Int
  var italic: Bool
  /// FreeType 的 FT_STYLE_FLAG_BOLD。
  var flaggedBold: Bool
}

/// libass `font_attributes_similarity` 与选面规则；与 Windows / Linux 实现逐字同式。
enum SubtitleLibassMatch {
  static func similarity(
    _ face: SubtitleFaceTraits, requestedWeight: Int, requestedItalic: Bool
  ) -> Int {
    var score = 0
    if requestedItalic && !face.italic {
      score += 1
    } else if !requestedItalic && face.italic {
      score += 4
    }
    var faceWeight = face.weight
    // 作者要的比面粗出 150 以上、面又没标粗体：libass 会合成加粗，按加粗后的
    // 视觉字重（+120）计距离。
    if requestedWeight > faceWeight + 150 && !face.flaggedBold {
      faceWeight += 120
    }
    score += (73 * abs(faceWeight - requestedWeight)) / 256
    return score
  }

  /// 按 [similarity] 选最像的一个，返回下标；同分取先出现的。空数组返回 -1。
  static func pick(
    _ faces: [SubtitleFaceTraits], requestedWeight: Int, requestedItalic: Bool
  ) -> Int {
    var best = -1
    var bestScore = 0
    for (index, face) in faces.enumerated() {
      let score = similarity(
        face, requestedWeight: requestedWeight, requestedItalic: requestedItalic)
      if best < 0 || score < bestScore {
        best = index
        bestScore = score
      }
    }
    return best
  }
}

/// 进程内的 face 列表与重放逻辑（libass 每个 ASS_Font 的 faces[]）。只在主线程用。
final class SubtitleFallbackResolver {
  struct Face {
    /// Skia 匹配用的族名（CoreText 族名）。
    let family: String
    /// libass get_fallback 的返回值（CoreText 上与 [family] 相同，诊断用）。
    let libassFamily: String
    /// libass 在该族里对请求字重 400 / 700（非斜体）选中的面的字重。
    let regularWeight: Int
    let boldWeight: Int
  }

  private struct Entry {
    let face: Face
    /// libass 用来查 cmap 的那个面（对请求字重 400 选中的面）。
    let regularFont: CTFont
  }

  /// 作者字体缺失时 libass 拿来建基底的「请求族名」的替身：必然不存在的名字，
  /// CoreText 给它的替身与给任何缺失字体的一样。
  private static let missingAuthorFamily = "Fushi Missing ASS Author Font"
  private static let requestRegular = 400  // ASS Bold=0
  private static let requestBold = 700  // ASS Bold=1

  private lazy var baseFont: CTFont = CTFontCreateWithName(
    SubtitleFallbackResolver.missingAuthorFamily as CFString, 0, nil)
  private var baseAttempted = false
  private var entries: [Entry] = []
  private(set) var faces: [Face] = []

  /// 依次解析 [codepoints]（按字幕文本出现顺序），返回每个码位落到的 face 下标
  /// （-1 = 系统里没有任何字体能画它）。新 face 追加到 [faces] 末尾，已有下标不变。
  func resolve(_ codepoints: [UInt32]) -> [Int] {
    if !baseAttempted {
      // ASS_Font 的第一个 face：get_fallback(…, 0)。
      baseAttempted = true
      if let base = getFallback(0) {
        _ = addFace(base)
      }
    }
    return codepoints.map { (codepoint: UInt32) -> Int in
      if codepoint == 0 || codepoint > 0x10FFFF
        || (codepoint >= 0xD800 && codepoint <= 0xDFFF)
      {
        return -1
      }
      return resolveOne(codepoint)
    }
  }

  private func resolveOne(_ codepoint: UInt32) -> Int {
    // libass：已有 face 按加入顺序查 cmap，第一个有这个字的就用。
    for (index, entry) in entries.enumerated()
    where Self.hasCharacter(entry.regularFont, codepoint) {
      return index
    }
    guard let picked = getFallback(codepoint) else { return -1 }
    let index = addFace(picked)
    // libass select_font 还要 check_glyph：族里选中的面没有这个字就不用它。
    guard index >= 0, Self.hasCharacter(entries[index].regularFont, codepoint)
    else { return -1 }
    return index
  }

  /// libass get_fallback：CoreText 级联给 [codepoint] 的字体；码位 > 0 时还要求它
  /// 真有这个字。
  private func getFallback(_ codepoint: UInt32) -> CTFont? {
    var little = codepoint.littleEndian
    let string: CFString? = withUnsafeBytes(of: &little) {
      (bytes: UnsafeRawBufferPointer) -> CFString? in
      CFStringCreateWithBytes(
        nil, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
        CFStringEncoding(CFStringBuiltInEncodings.UTF32LE.rawValue), false)
    }
    guard let string = string else { return nil }
    let font = CTFontCreateForString(baseFont, string, CFRange(location: 0, length: 1))
    if codepoint > 0 && !Self.hasCharacter(font, codepoint) {
      return nil
    }
    return font
  }

  /// 把 get_fallback 得到的字体按 libass 规则落成一个 face（同族已在列表里就复用），
  /// 返回下标；失败 -1。
  private func addFace(_ picked: CTFont) -> Int {
    let family = CTFontCopyFamilyName(picked) as String
    if family.isEmpty { return -1 }
    if let existing = entries.firstIndex(where: {
      $0.face.libassFamily.caseInsensitiveCompare(family) == .orderedSame
    }) {
      return existing
    }
    var members: [CTFont] = []
    let descriptor = CTFontDescriptorCreateWithAttributes(
      [kCTFontFamilyNameAttribute as String: family] as CFDictionary)
    let mandatory = NSSet(object: kCTFontFamilyNameAttribute as String) as CFSet
    if let matches = CTFontDescriptorCreateMatchingFontDescriptors(descriptor, mandatory)
      as? [CTFontDescriptor]
    {
      for match in matches {
        let font = CTFontCreateWithFontDescriptor(match, 0, nil)
        if (CTFontCopyFamilyName(font) as String)
          .caseInsensitiveCompare(family) == .orderedSame
        {
          members.append(font)
        }
      }
    }
    if members.isEmpty {
      members.append(picked)
    }
    let traits = members.map(Self.traitsOf)
    let regular = SubtitleLibassMatch.pick(
      traits, requestedWeight: Self.requestRegular, requestedItalic: false)
    let bold = SubtitleLibassMatch.pick(
      traits, requestedWeight: Self.requestBold, requestedItalic: false)
    let face = Face(
      family: family, libassFamily: family,
      regularWeight: traits[regular].weight, boldWeight: traits[bold].weight)
    entries.append(Entry(face: face, regularFont: members[regular]))
    faces.append(face)
    return entries.count - 1
  }

  private static func hasCharacter(_ font: CTFont, _ codepoint: UInt32) -> Bool {
    guard let scalar = Unicode.Scalar(codepoint) else { return false }
    let units = Array(String(Character(scalar)).utf16)
    var glyphs = [CGGlyph](repeating: 0, count: units.count)
    return CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
  }

  private static func readUInt16(_ data: Data, _ offset: Int) -> Int? {
    guard offset + 2 <= data.count else { return nil }
    let start = data.startIndex + offset
    return (Int(data[start]) << 8) | Int(data[start + 1])
  }

  /// FreeType 从字体表读出的样式（libass `ass_face_get_weight` /
  /// `ass_face_get_style_flags` 的输入）：有 OS/2 表时看 fsSelection（bit 0 / bit 9
  /// 斜体，bit 5 粗体），否则看 head.macStyle（bit 1 斜体，bit 0 粗体）。
  private static func traitsOf(_ font: CTFont) -> SubtitleFaceTraits {
    var weightClass = 0
    var italic = false
    var bold = false
    if let os2 = CTFontCopyTable(font, CTFontTableTag(kCTFontTableOS2), [])
      as Data?
    {
      weightClass = readUInt16(os2, 4) ?? 0
      let fsSelection = readUInt16(os2, 62) ?? 0
      italic = (fsSelection & 0x201) != 0
      bold = (fsSelection & 0x20) != 0
    } else if let head = CTFontCopyTable(font, CTFontTableTag(kCTFontTableHead), [])
      as Data?
    {
      let macStyle = readUInt16(head, 44) ?? 0
      italic = (macStyle & 0x2) != 0
      bold = (macStyle & 0x1) != 0
    }
    // ass_face_get_weight：usWeightClass 0 → 按粗体标志 400 / 700，1～9 是旧式
    // 档位（×100），其余照原值。
    let weight: Int
    switch weightClass {
    case 0: weight = bold ? 700 : 400
    case 1...9: weight = weightClass * 100
    default: weight = weightClass
    }
    return SubtitleFaceTraits(weight: weight, italic: italic, flaggedBold: bold)
  }
}
