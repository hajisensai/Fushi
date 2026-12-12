## BUG-5967 · 安卓选大文件后页面几十秒毫无反应：选择器在把文件复制进缓存，没有任何提示
- **报告**：2026-12-02（在安卓模拟器上导入 2.6 GB 的牌组包时实测）
- **真实性**：✅ 真 bug，模拟器复现：复习页「导入 → .apkg」选中 2.6 GB 的包后，系统选择器关掉、页面回到原样，约 25 秒什么都
  没有，之后才弹出导入选项。这段时间 file_picker 的安卓实现在把整个文件复制进 `cache/file_picker/`（`du` 看着缓存从 0 涨到
  2.5 GB），看起来就是「点了没反应」。
  - 根因：file_picker 的移动端实现（`FilePickerIO`，安卓 `FilePickerDelegate`、iOS 同理）选完先复制进 app 缓存再返回路径，
    并一直通过 `onFileLoading`（picking → done）报这段复制的起止；二十几处 `FilePicker.platform.pickFiles(` 调用点没有一处接
    这个回调（`grep onFileLoading fushi/lib` 只有 Windows 装饰层的透传），也没有任何统一的地方接。
  - 同类：所有经 `pickFiles` 选文件的地方都有（牌组、字幕、字体、词典 zip、反馈附件、视频……），文件越大越明显。
- **[x] ① 已修复** — 修在 `FilePicker.platform` 这一层装一次（同 BUG-3286 的 Windows 装饰层）：
  `fushi/lib/src/platform/mobile/file_picker_copy_notice.dart` 的 `FilePickerCopyNotice` 给每次 `pickFiles` 挂上
  `onFileLoading`，picking 时弹 `FushiToast.showOngoing`（「正在准备所选文件…」，带转圈、不自动消失，M3E / Apple 两套都画），
  done 或选择结束（取消、出错）时收起；调用方自己的回调照常收到。只在注册实现是 `FilePickerIO` 时装（`main.dart`
  `installFilePickerCopyNotice()`），现有与以后新增的调用点都不用改。`FushiToast` 新增 `showOngoing`
  （与普通 toast 共用底部位置，被顶替后旧收起函数不误收新的）。集成时按 develop 的结构重做：转圈画在两套公共组件里
  （M3E `FushiToastCapsule` 的 `busy` 画波浪环、Apple `FushiAppleToastHud` 的 `busy` 画系统菊花，都经
  `FushiCircularProgressIndicator` 分派）；`showOngoing` 返回的收起函数就是 `_insertToastEntry` 里普通 toast 到时
  收起走的那一条（`handle.dismiss` 播退场再摘），没有另立 `FushiOngoingNotice` 关闭机制。
- **[x] ② 已加自动化测试** — `fushi/test/platform/file_picker_copy_notice_test.dart`（复制开始弹、结束收；取消不弹；出错没报
  done 也收；重复 picking 只弹一次；参数原样透传；只包 `FilePickerIO`、重复装不套两层；`main()` 装了它）；
  `fushi/test/utils/misc/fushi_toast_ongoing_test.dart`（M3E / Apple 都带转圈、不自己消失、调收起函数后收起；被顶替后旧收起函数不误收；
  无 overlay 时收起函数无害）；`fushi/test/tools/file_picker_discipline_guard_test.dart` 的装饰层透传守卫改成登记表，两个装饰层
  各自只许改写登记的那一个参数、按登记的门安装。
- **备注**：复制本身省不掉——SAF 给的是 content URI，导入要随机读 zip，`dart:io` 读不了 URI；拿到全文件访问权限时统一入口
  `real_path_directory_picker.dart` 已经直接给真实路径、不复制。
