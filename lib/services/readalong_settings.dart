import 'package:shared_preferences/shared_preferences.dart';

/// Settings for read-along transcription, which runs in the app and calls Groq
/// directly.
///
/// Stored under plain (unscoped) keys on purpose: the key belongs to the person,
/// not to an Audiobookshelf account, local books need it without any account,
/// and backups only export the keys they list, so it never leaves the device.
///
/// Deliberately separate from the on-device Whisper bookmark feature
/// (`PlayerSettings.getTranscriptionEnabled`): different feature, same word.
class ReadAlongSettings {
  static const apiKeyPref = 'readalong_groq_api_key';
  static const modelPref = 'readalong_groq_model';

  static const models = ['whisper-large-v3-turbo', 'whisper-large-v3'];

  static Future<String?> getApiKey() async {
    final v = (await SharedPreferences.getInstance()).getString(apiKeyPref);
    return (v?.trim().isNotEmpty ?? false) ? v!.trim() : null;
  }

  static Future<void> setApiKey(String? key) async {
    final prefs = await SharedPreferences.getInstance();
    final v = key?.trim() ?? '';
    if (v.isEmpty) {
      await prefs.remove(apiKeyPref);
    } else {
      await prefs.setString(apiKeyPref, v);
    }
  }

  static Future<String> getModel() async {
    final v = (await SharedPreferences.getInstance()).getString(modelPref);
    return models.contains(v) ? v! : models.first;
  }

  static Future<void> setModel(String model) async {
    await (await SharedPreferences.getInstance()).setString(modelPref, model);
  }
}
