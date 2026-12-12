import 'dart:io';

/// 网页档控制器（`_WebVideoPlaybackController`，架构重构 H7 第二步，BUG-5839）所在文件。
const String webVideoControllerPath =
    'lib/src/pages/implementations/video_fushi/web_source.part.dart';

/// 网页档控制器的源码，供钉接线的源码守卫读。
///
/// 控制器是页面库里的独立类，访问页面成员一律经 `_state.`（`_state.appModel`、
/// `_state._controller`、`_state.widget`……）。守卫钉的是接线本身（调了谁、传了什么、
/// 判了什么），不是接收者：读出来时去掉 `_state.` 前缀，与页面里同一段接线逐字可比，
/// 守卫不因「这段代码住在控制器还是页面扩展里」而变。
String readWebVideoControllerSource() => File(
  webVideoControllerPath,
).readAsStringSync().replaceAll('\r\n', '\n').replaceAll('_state.', '');
