import 'scoped_prefs.dart';

/// Persisted settings for the self-hosted transcription server
/// (audiobook-server) that backs read-along.
///
/// Deliberately separate from the on-device Whisper bookmark feature
/// (`PlayerSettings.getTranscriptionEnabled`): different feature, same word.
/// The server needs no auth for its transcribe/jobs/VTT routes, so the base
/// URL is the only setting. Stored per account via [ScopedPrefs], like the
/// rest of Absorb's server connections.
class ReadAlongSettings {
  static const serverUrlKey = 'readAlongServerUrl';

  static String _clean(String url) =>
      url.trim().replaceAll(RegExp(r'/+$'), '');

  /// The configured server base URL (no trailing slash), or null when unset.
  static Future<String?> getServerUrl() async {
    final v = await ScopedPrefs.getString(serverUrlKey);
    return (v?.trim().isNotEmpty ?? false) ? _clean(v!) : null;
  }

  /// Save [url], or clear the setting when it is null/blank.
  static Future<void> setServerUrl(String? url) async {
    final v = url?.trim() ?? '';
    if (v.isEmpty) {
      await ScopedPrefs.remove(serverUrlKey);
    } else {
      await ScopedPrefs.setString(serverUrlKey, _clean(v));
    }
  }
}
