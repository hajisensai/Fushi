import 'package:fushi_core/fushi_core.dart';

/// 一次导入落到了书库的哪一行，以及这一行是不是本次建的。
///
/// 导入撞上「受管内容已丢」的同名书时不建新行，而是把内容换进原条目（就地恢复，见
/// `EpubImporter.placeUnderResolvedTitle`），返回的是用户原来那本书的键。导入之后还有
/// 后续步骤、失败要撤掉这次导入的调用方，只凭键分不出两者，会把用户原来的行连同进度、
/// 书签一起删掉（BUG-7041）。所以回滚只能经 [rollBack]。
final class BookImportLanding {
  const BookImportLanding({required this.bookKey, required this.restored});

  final String bookKey;

  /// true = 内容换进了原有的行，本次没有建行。
  final bool restored;

  /// 撤掉这次导入：只删本次新建的行（书目录是这一行的受管文件，由回收器删）。就地
  /// 恢复的行原样留着——它在这次导入之前就在，内容现在又能读了。返回是否删了行。
  Future<bool> rollBack(FushiDatabase db) async {
    if (restored) return false;
    return await db.deleteEpubBook(bookKey) > 0;
  }
}
