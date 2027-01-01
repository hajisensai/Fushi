#ifndef FLUTTER_INAPPWEBVIEW_PLUGIN_UTIL_TEST_MUTE_H_
#define FLUTTER_INAPPWEBVIEW_PLUGIN_UTIL_TEST_MUTE_H_

#include <windows.h>

#include <string>

namespace flutter_inappwebview_plugin
{
  // 集成测试静音：设了环境变量 FUSHI_TEST_MUTE_AUDIO 时给浏览器进程加 --mute-audio。进程级静音
  // 才盖得住页面起播前的头几秒和广告。同一目录的环境参数必须一致，所以两处建环境都经这里；
  // 正式运行没有这个变量，参数原样返回。
  static inline std::wstring WithTestMute(std::wstring arguments)
  {
    if (GetEnvironmentVariableW(L"FUSHI_TEST_MUTE_AUDIO", nullptr, 0) == 0) {
      return arguments;
    }
    if (!arguments.empty()) {
      arguments += L" ";
    }
    return arguments + L"--mute-audio";
  }
}

#endif // FLUTTER_INAPPWEBVIEW_PLUGIN_UTIL_TEST_MUTE_H_
