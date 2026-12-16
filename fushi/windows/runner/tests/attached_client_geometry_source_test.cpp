// release 也要真断言：NDEBUG 会把 assert 编成空语句（写法同
// attached_overlayability_source_test.cpp）。
#undef NDEBUG

#include <cassert>
#include <fstream>
#include <iterator>
#include <string>

#ifndef FUSHI_RUNNER_SOURCE_DIR
#error FUSHI_RUNNER_SOURCE_DIR must identify the Windows runner source tree
#endif

namespace {

std::string FunctionSlice(const std::string &source, const char *start,
                          const char *next) {
  const size_t begin = source.find(start);
  assert(begin != std::string::npos);
  const size_t end = source.find(next, begin + 1);
  assert(end != std::string::npos);
  return source.substr(begin, end - begin);
}

} // namespace

// 客户区暂时为空（最小化 / 切显示模式）是几何状态，不是目标丢失：
//  - ResolveTarget 只确认身份，不因空客户区失败；
//  - InspectTarget 照常建表面（WinEvent 钩子才有地方观察恢复），回复的
//    state / status / 是否带 client 只由 attached_inspect_outcome::Classify
//    决定（各格的取值由 attached_inspect_outcome_test.cpp 按行为测），这里只
//    钉接线：InspectTarget 不得绕过它自己拼状态串；
//  - SyncToTarget 对同一类错误同样归为 targetMappingUnavailable。
// inspect 与 sync 共用 IsClientGeometryUnavailable，避免各写各的字符串。
int main() {
  std::ifstream input(std::string(FUSHI_RUNNER_SOURCE_DIR) +
                      "/attached_text_surface_window.cpp");
  assert(input.good());
  const std::string source((std::istreambuf_iterator<char>(input)),
                           std::istreambuf_iterator<char>());

  const std::string resolve = FunctionSlice(
      source, "bool AttachedTextSurfaceWindow::ResolveTarget(",
      "void AttachedTextSurfaceWindow::RefreshPresentationWindow()");
  assert(resolve.find("target_client_unavailable") == std::string::npos);

  const std::string inspect = FunctionSlice(
      source, "AttachedTextSurfaceWindow::InspectTarget(",
      "AttachedTextSurfaceWindow::StartCalibration(");
  assert(inspect.find("IsClientGeometryUnavailable(") != std::string::npos);
  assert(inspect.find("EnsureWindow(") != std::string::npos);
  assert(inspect.find("attached_inspect_outcome::Classify(") !=
         std::string::npos);
  assert(inspect.find("\"shieldHandshakePending\"") == std::string::npos);
  assert(inspect.find("\"targetMappingUnavailable\"") == std::string::npos);

  const std::string sync = FunctionSlice(
      source, "void AttachedTextSurfaceWindow::SyncToTarget()",
      "if (capture_token_.active)");
  assert(sync.find("IsClientGeometryUnavailable(") != std::string::npos);
  return 0;
}
