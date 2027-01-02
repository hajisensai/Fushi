// An exclusive lock on a file, asked for without waiting: the one place that
// tells "somebody else has it" from "it cannot be locked at all". Taking every
// failure for the first makes a caller that waits for its turn wait out its
// whole limit on a file system without locks, and then name a process that is
// not there.
//
// Only dart:* imports: the scheduler and the cloud machines' scripts use it.
import 'dart:io';

/// Windows `ERROR_SHARING_VIOLATION`, `ERROR_LOCK_VIOLATION`,
/// `ERROR_IO_PENDING` (how LockFileEx may word the second).
const int _windowsSharingViolation = 32;
const List<int> _windowsHeld = <int>[33, 997];

/// What fcntl(F_SETLK) says of a lock somebody has: `EACCES`, and `EAGAIN` of
/// Linux / of the BSDs (macOS).
const List<int> _posixHeld = <int>[13, 11, 35];

/// Whether [e], of [RandomAccessFile.lockSync] without blocking, means that
/// another process has the lock.
bool fileLockHeld(FileSystemException e) =>
    (Platform.isWindows ? _windowsHeld : _posixHeld).contains(
      e.osError?.errorCode,
    );

/// The exclusive lock on [f], made when it is not there, or null while another
/// process has it. It is let go by closing the result. Also null on Windows
/// while the file is open without sharing or is being deleted. Throws when the
/// file cannot be opened or locked for any other reason.
///
/// POSIX record locks do not conflict within one process, and closing any
/// handle of the file lets go of them: one owner at a time in a process is the
/// caller's to see to.
RandomAccessFile? tryLockFile(File f) {
  final RandomAccessFile raf;
  try {
    raf = f.openSync(mode: FileMode.append);
  } on FileSystemException catch (e) {
    if (Platform.isWindows &&
        e.osError?.errorCode == _windowsSharingViolation) {
      return null;
    }
    rethrow;
  }
  try {
    raf.lockSync(FileLock.exclusive);
    return raf;
  } on FileSystemException catch (e) {
    raf.closeSync();
    if (fileLockHeld(e)) return null;
    rethrow;
  }
}
