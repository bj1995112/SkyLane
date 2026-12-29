import 'dart:io';

/// Tolerant temp-directory cleanup for tests.
///
/// CI runners are slower than local machines: debounced persistence,
/// background rule-set downloads and engine timers can still be writing
/// into a test's temp directory when tearDown runs, so a bare
/// `delete(recursive: true)` races those writers and fails with
/// "Directory not empty" / PathNotFoundException, turning an otherwise
/// green suite red. Retry briefly to let in-flight writes land, then
/// give up quietly — a leftover directory under the system temp dir is
/// harmless and must never fail a test.
extension TempDirCleanup on Directory {
  Future<void> deleteTemp() async {
    for (int attempt = 0; attempt < 20; attempt++) {
      try {
        if (!await exists()) return;
        await delete(recursive: true);
        return;
      } on FileSystemException {
        // Writer still active (or the directory vanished mid-delete):
        // wait a beat and retry; after ~2s of retries, stop caring.
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }
}
