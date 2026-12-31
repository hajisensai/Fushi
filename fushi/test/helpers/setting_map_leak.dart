import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/text/setting_map.dart';

/// 换词表泄露测试用的原词：每个字都不会在别处出现，露出半个词也查得到。
const String kLeakSecret = 'ヰヱヲヮヸヹ';
const String kLeakMarker = '[[SETTING_SECRET]]';

/// 第二条与原词的第一个字相连：「ん」后面直接跟原词时会先命中它，原词剩下的字就露出来。
SettingMap leakSettingMap() => SettingMap.parse(
  'id\tsource\treplacement\nSECRET\t$kLeakSecret\t代わり\nNEAR\tんヰ\t近い\n',
);

/// 占位标记放在各种会被规整 / 截断 / 连字的位置。
const List<String> kLeakTexts = <String>[
  kLeakMarker,
  '  $kLeakMarker ',
  'ん$kLeakMarker',
  'ああああああああああ$kLeakMarker',
  'あああああああああああああああああああああああああああああああああああああ$kLeakMarker',
  'ああああああああああああああああああああああああああああああああああああああああああああああああああああああああああああ'
      'ああああああああああああああああああああああああああああああああああああああああああああああああああああああああああ$kLeakMarker',
];

/// 执行 [run]，返回对方看得到的全部内容：结果，或失败的错误码、文字与详情。
Future<String> visibleOf(
  Future<Object?> Function() run,
  String Function(Object? value) encode,
) async {
  try {
    return encode(await run());
  } on CtlFailure catch (f) {
    return '${f.status} ${f.code} ${f.message} ${encode(f.details)}';
  }
}

/// [shown] 里出现的原词的字。
Set<String> leakedIn(String shown) => <String>{
  for (final String c in kLeakSecret.split(''))
    if (shown.contains(c)) c,
};
