import 'git_transfer_test.dart' show GitTransferPart, gitTransferTests;

/// 写工作树文件时断开或写不全。
void main() => gitTransferTests(GitTransferPart.files);
