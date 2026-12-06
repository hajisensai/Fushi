// BUG-5873：视频元数据身份的规范化只有一个口径——Dart 侧 [videoIdentityTrim] /
// [videoIdentityFold] 必须与按身份查库用的 SQLite `trim(x)` / `lower(trim(x))` 逐字
// 相同，否则「库里筛候选、Dart 里再判」会漏行。这里拿真 SQLite 逐条对照：谁把 Dart 侧
// 换回 `String.trim()` / `toLowerCase()`（认 Unicode 空白与字母），`\t` / NBSP / `Ä`
// 这些用例就红。
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

const List<String> _samples = <String>[
  '',
  ' ',
  'abc',
  '  AniList  ',
  'TT0042',
  'ÄBC',
  'Äbc',
  'ß',
  'İstanbul',
  'ΣΟΦΙΑ',
  'ＡＢＣ',
  '123\t',
  '\t123',
  ' 123\t ',
  ' y',
  'y ',
  '　z　',
  'a\nb\n',
  '\r\nX',
  '😀AB😀',
  'MiXeD-Case_09 ',
];

void main() {
  test(
    'videoIdentityTrim / videoIdentityFold 与 SQLite trim / lower(trim) 逐字相同',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      for (final String raw in _samples) {
        final QueryRow row = await db
            .customSelect(
              'SELECT trim(?1) AS t, lower(trim(?1)) AS f',
              variables: <Variable<Object>>[Variable<String>(raw)],
            )
            .getSingle();
        expect(videoIdentityTrim(raw), row.read<String>('t'), reason: raw);
        expect(videoIdentityFold(raw), row.read<String>('f'), reason: raw);
      }
    },
  );

  test('videoIdentityFoldSql 发出的就是 lower(trim(…))（与 v184 身份索引同一表达式）', () {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final GenerationContext context = GenerationContext.fromDb(db);
    videoIdentityFoldSql(
      db.videoDownloadJobs.metadataProvider,
    ).writeInto(context);
    expect(
      context.sql.replaceAll('"', '').toLowerCase(),
      matches(
        RegExp(r'^lower\(trim\((video_download_jobs\.)?metadata_provider\)\)$'),
      ),
    );
  });
}
