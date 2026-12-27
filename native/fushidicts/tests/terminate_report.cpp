// Linked into every test executable (end of CMakeLists.txt). An exception that
// escapes a test's main() ends in std::terminate, and a Release MSVC build then
// dies with 0xc0000409 and no output at all: the log says which test broke but
// not why. Print the exception first.
//
// MSVC keeps the terminate handler per thread; static initialisation runs on the
// main thread, which is the one whose exceptions nobody else reports.
#include <cstdio>
#include <cstdlib>
#include <exception>

namespace {

[[noreturn]] void report_and_abort() {
  if (const std::exception_ptr e = std::current_exception()) {
    try {
      std::rethrow_exception(e);
    } catch (const std::exception& ex) {
      std::fprintf(stderr, "FAIL: uncaught exception: %s\n", ex.what());
    } catch (...) {
      std::fprintf(stderr, "FAIL: uncaught exception of unknown type\n");
    }
  } else {
    std::fprintf(stderr, "FAIL: std::terminate called without an exception\n");
  }
  std::fflush(stderr);
  std::abort();
}

const std::terminate_handler previous = std::set_terminate(report_and_abort);

}  // namespace
