/// Local (file) backup export / import — the offline half of
/// 账号与云备份.
///
/// "本地优先" is not an account system: all state already lives in
/// the app-private store (see app_store.dart), and this file is
/// what lets the user take that state out as a real file and bring
/// it back, without any server. The payload is exactly the WebDAV
/// backup envelope (buildBackupJson / parseBackupJson in
/// webdav_sync.dart), so a locally exported file can be uploaded to
/// WebDAV by hand and a WebDAV backup file can be imported here;
/// the WebDAV password (and the other local secrets) are stripped
/// by buildBackupJson either way.
///
/// Transport is the platform file picker: export goes through
/// KernelChannel.saveTextFile (Android ACTION_CREATE_DOCUMENT, so
/// the file lands where the user chooses — writing into the
/// app-private directory would be unreachable from a file manager),
/// import through KernelChannel.pickTextFile
/// (ACTION_OPEN_DOCUMENT). This library only holds the pure,
/// testable pieces: the suggested file name and the size guard.
library;

/// Suggested export file name, timestamped so repeated exports do
/// not silently overwrite each other in the same folder:
/// `skylane-backup-20261229-171200.json`.
String localBackupFileName(DateTime now) {
  String two(int v) => v.toString().padLeft(2, '0');
  return 'skylane-backup-${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}${two(now.second)}.json';
}

/// Largest backup file the local import accepts. Matches the
/// parseBackupJson guard and the SAF picker cap in KernelChannel.kt
/// so a file this app exported can always be imported back.
const int localBackupMaxBytes = 64 * 1024 * 1024;
