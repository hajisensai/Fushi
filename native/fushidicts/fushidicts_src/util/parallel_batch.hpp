#pragma once

#include <algorithm>
#include <atomic>
#include <cstddef>
#include <future>
#include <system_error>
#include <thread>
#include <vector>

namespace fushi::parallel_batch {

// 一批纯计算（压缩、折叠）最多用几个线程（含调用线程）。取一半核心、封顶 4：导入 / 补建
// 都在后台跑，手机上不把所有核心占满；再多线程时串行的读、写已经是瓶颈。
inline unsigned workers() {
  return std::clamp(std::thread::hardware_concurrency() / 2, 1u, 4u);
}

// 对 [0, n) 的每个下标调一次 fn(worker, index)，全部做完才返回。worker ∈ [0, worker_count)，
// 同一个 worker 号不会并发，用来挑每线程一份的上下文。结果由调用方按下标存放、按下标顺序
// 消费，所以产物与线程数、调度无关。调用线程自己也干活；线程开不出来就少用几个，最差退化
// 成单线程。fn 抛的异常在全部线程停下之后重抛。
template <typename Fn>
void run(size_t n, unsigned worker_count, Fn&& fn) {
  std::atomic<size_t> next{0};
  auto work = [&](unsigned worker) {
    try {
      for (size_t i = next.fetch_add(1); i < n; i = next.fetch_add(1)) fn(worker, i);
    } catch (...) {
      next.store(n);  // 其余线程不再领新活
      throw;
    }
  };
  // 析构会等线程结束（std::async 的 future），所以 work(0) 抛出时栈上的引用仍然有效。
  std::vector<std::future<void>> others;
  const size_t wanted = std::min<size_t>(worker_count, n);
  others.reserve(wanted);
  for (size_t w = 1; w < wanted; w++) {
    try {
      others.push_back(std::async(std::launch::async, work, static_cast<unsigned>(w)));
    } catch (const std::system_error&) {
      break;
    }
  }
  work(0);
  for (std::future<void>& f : others) f.get();
}

}  // namespace fushi::parallel_batch
