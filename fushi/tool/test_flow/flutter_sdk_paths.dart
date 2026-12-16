// Keep launcher path lookup independent of the SDK builder and pub-cache traversal.
/// Repo-relative file naming this checkout's entry (gitignored via .dart_tool/).
const String kRecordFile = '.dart_tool/fushi_flutter_root';

/// Entry-relative manifest, written as the last step of a checked build.
const String kEntryManifest = 'bin/cache/fushi-sdk-entry.json';
