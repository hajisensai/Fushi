// The single job and its two matrix replacements in main.yml. A queue
// hint never authorizes posting a result or choosing a timing table.
const _hostedLibraryJobs = <String>{
  'host-test-libs',
  'host-test-libs (rust)',
  'host-test-libs (audit-cpp)',
};

/// One observation of Actions jobs before the unit matrix is created.
/// Feed only checks for the current head, with lower-case REST statuses.
class LibraryQueue {
  final _queued = <String>{};
  bool _beforeMatrix = true;

  void add(String name, Object? status, Object? conclusion) {
    // A PR edit may leave a skipped run with unexpanded matrix labels.
    if (status == 'completed' &&
        conclusion == 'skipped' &&
        (_hostedLibraryJobs.contains(name) || name.contains(r'${{'))) {
      return;
    }
    if (name.startsWith('unit-tests') || name.startsWith('affected-tests')) {
      _beforeMatrix = false;
    }
    if (_hostedLibraryJobs.contains(name) &&
        (status != 'queued' || !_queued.add(name))) {
      _beforeMatrix = false;
    }
  }

  Set<String> get jobs {
    if (!_beforeMatrix ||
        (_queued.contains('host-test-libs') && _queued.length > 1)) {
      return const {};
    }
    return _queued;
  }
}
