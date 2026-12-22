import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/groq_client.dart';
import '../services/readalong_api_client.dart';
import '../services/readalong_settings.dart';
import '../widgets/overlay_toast.dart';

/// Advanced > Read-along transcription: the Groq key and model used to
/// transcribe chapters.
///
/// Deliberately NOT called `TranscriptionSettingsScreen` - that name belongs
/// to the unrelated on-device Whisper bookmark feature. (The class keeps its
/// older "Server" name from when a separate server did the work.)
class ReadAlongServerSettingsScreen extends StatefulWidget {
  const ReadAlongServerSettingsScreen({super.key});

  @override
  State<ReadAlongServerSettingsScreen> createState() =>
      _ReadAlongServerSettingsScreenState();
}

class _ReadAlongServerSettingsScreenState
    extends State<ReadAlongServerSettingsScreen> {
  bool _loaded = false;
  bool _testing = false;
  String _model = ReadAlongSettings.models.first;
  final _keyController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _keyController.text = await ReadAlongSettings.getApiKey() ?? '';
    final model = await ReadAlongSettings.getModel();
    if (!mounted) return;
    setState(() {
      if (ReadAlongSettings.models.contains(model)) _model = model;
      _loaded = true;
    });
  }

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l = AppLocalizations.of(context)!;
    await ReadAlongSettings.setApiKey(_keyController.text);
    if (!mounted) return;
    showOverlayToast(context, l.readAlongServerUrlSaved,
        icon: Icons.check_circle_outline_rounded);
  }

  Future<void> _test() async {
    final l = AppLocalizations.of(context)!;
    setState(() => _testing = true);
    await ReadAlongSettings.setApiKey(_keyController.text);
    final error = await GroqClient.checkKey(_keyController.text.trim());
    if (!mounted) return;
    setState(() => _testing = false);
    showOverlayToast(
      context,
      error == null
          ? l.readAlongServerConnected
          : '${l.readAlongServerUnreachable}: $error',
      icon: error == null
          ? Icons.check_circle_outline_rounded
          : Icons.error_outline_rounded,
    );
  }

  Future<void> _clearQueue() async {
    final l = AppLocalizations.of(context)!;
    await ReadAlongApiClient().clearQueue();
    if (!mounted) return;
    showOverlayToast(context, l.readAlongQueueCleared,
        icon: Icons.check_circle_outline_rounded);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final l = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(title: Text(l.readAlongSettingsTitle)),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                Text(
                  l.readAlongServerUrlHint,
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _keyController,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: l.readAlongServerUrlLabel,
                    hintText: 'gsk_...',
                    prefixIcon: const Icon(Icons.key_rounded),
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _save(),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _save,
                        icon: const Icon(Icons.check_rounded),
                        label: Text(l.save),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _testing ? null : _test,
                        icon: _testing
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.wifi_find_rounded),
                        label: Text(l.readAlongServerTest),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Text(l.readAlongModelLabel, style: tt.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final model in ReadAlongSettings.models)
                      ChoiceChip(
                        label: Text(model),
                        selected: _model == model,
                        onSelected: (_) {
                          setState(() => _model = model);
                          ReadAlongSettings.setModel(model);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                OutlinedButton.icon(
                  onPressed: _clearQueue,
                  icon: const Icon(Icons.playlist_remove_rounded),
                  label: Text(l.readAlongClearQueue),
                ),
                const SizedBox(height: 20),
                Text(
                  l.readAlongServerNoAuthNote,
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              ],
            ),
    );
  }
}
