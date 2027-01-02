import 'srs_browse_page_test.dart' show SrsBrowsePart, srsBrowsePageTests;

/// 只跑一套外观的用例：预览、检查器、表格、选列、健康条。
void main() => srsBrowsePageTests(SrsBrowsePart.single);
