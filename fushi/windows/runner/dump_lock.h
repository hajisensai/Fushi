#ifndef RUNNER_DUMP_LOCK_H_
#define RUNNER_DUMP_LOCK_H_

// 写 dump 用的互斥（crash_dump.cpp）。崩溃 filter 里也要能用，所以：
//  - 不分配堆内存：内核 mutex 在静态初始化时建好，进程生命周期内不关；
//  - 能限时等：持有者可能正等着崩溃线程握着的堆锁，无限期等会互相等死；
//  - 不重入：写 dump 途中同一线程再崩一次，要看到「拿不到」，而不是像裸 mutex 那样
//    又放它进去踩自己写到一半的内容；
//  - 持有者没放就没了（线程被结束）不会永远占着，由下一个等的线程接手。

#include <windows.h>

#include <atomic>

namespace fushi
{
  class DumpLock
  {
  public:
    DumpLock() : mutex_(CreateMutexW(nullptr, FALSE, nullptr)) {}
    DumpLock(const DumpLock&) = delete;
    DumpLock& operator=(const DumpLock&) = delete;

    // 最多等 [wait_ms] 毫秒；0 = 不等。
    bool Acquire(DWORD wait_ms)
    {
      const DWORD self = GetCurrentThreadId();
      if (owner_.load() == self) return false;
      const DWORD result = WaitForSingleObject(mutex_, wait_ms);
      if (result != WAIT_OBJECT_0 && result != WAIT_ABANDONED) return false;
      owner_.store(self);
      return true;
    }

    // 只能由持有者调用。
    void Release()
    {
      owner_.store(0);
      ReleaseMutex(mutex_);
    }

    bool IsHeld() const { return owner_.load() != 0; }

  private:
    const HANDLE mutex_;
    std::atomic<DWORD> owner_{0};  // 0 不是合法的线程 id
  };

  class DumpLockHold
  {
  public:
    DumpLockHold(DumpLock& lock, DWORD wait_ms)
      : lock_(lock), held_(lock.Acquire(wait_ms)) {}
    ~DumpLockHold() { if (held_) lock_.Release(); }
    DumpLockHold(const DumpLockHold&) = delete;
    DumpLockHold& operator=(const DumpLockHold&) = delete;

    bool held() const { return held_; }

  private:
    DumpLock& lock_;
    const bool held_;
  };
}

#endif  // RUNNER_DUMP_LOCK_H_
