import 'package:fushi/src/lookup/popup_dictionary_entry.dart';

/// 测试替身用的弹窗入口：列数给定值、热复用对账恒「偏好没变」，不读偏好
/// 也不碰库与词典引擎。替身 AppModel 覆写 `createPopupDictionaryEntry()` 返回它。
///
/// [columns] 每次现取，「翻一个输入看失效」的用例可以传读自己可变字段的
/// 闭包。
class FixedPopupDictionaryEntry extends PopupDictionaryEntry {
  FixedPopupDictionaryEntry(super.app, {int Function()? columns})
    : _columns = columns ?? _one;

  static int _one() => 1;

  final int Function() _columns;

  @override
  int get popupDictionaryColumns => _columns();

  @override
  Future<bool> refreshForWarmDictionaryPopup() async => false;
}
