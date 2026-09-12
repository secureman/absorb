import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/readalong_api_client.dart';
import '../services/readalong_settings.dart';
import '../widgets/overlay_toast.dart';

/// Advanced > Read-along server: base URL of the self-hosted transcription
/// server (audiobook-server) that backs read-along.
///
/// Deliberately NOT called `TranscriptionSettingsScreen` — that name belongs
/// to the unrelated on-device Whisper bookmark feature. The transcription
/// server needs no login for its transcribe/jobs/VTT routes, so this screen
/// only asks for the base URL.
class ReadAlongServerSettingsScreen extends StatefulWidget {
  const ReadAlongServerSettingsScreen({super.key});

  @override
  State<ReadAlongServerSettingsScreen> createState() =>
      _ReadAlongServerSettingsScreenState();
}

class _ReadAlongServerSettingsScreenState
    extends State<ReadAlongServerSettingsScreen> {
  bool _loaded = false;
  bool _saving = false;
  bool _testing = false;
  bool? _reachable;
  final _urlController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _urlController.text = await ReadAlongSettings.getServerUrl() ?? '';
    if (mounted) setState(() => _loaded = true);
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l = AppLocalizations.of(context)!;
    setState(() {
      _saving = true;
      _reachable = null;
    });
    await ReadAlongApiClient().setServerUrl(_urlController.text);
    if (!mounted) return;
    setState(() => _saving = false);
    showOverlayToast(context, l.readAlongServerUrlSaved,
        icon: Icons.check_circle_outline_rounded);
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _reachable = null;
    });
    // Persist first so the health check probes what was just typed.
    await ReadAlongApiClient().setServerUrl(_urlController.text);
    final ok = await ReadAlongApiClient().checkHealth();
    if (!mounted) return;
    setState(() {
      _testing = false;
      _reachable = ok;
    });
    final l = AppLocalizations.of(context)!;
    showOverlayToast(
      context,
      ok ? l.readAlongServerConnected : l.readAlongServerUnreachable,
      icon: ok ? Icons.check_circle_outline_rounded : Icons.error_outline_rounded,
    );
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
                  controller: _urlController,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: l.readAlongServerUrlLabel,
                    hintText: 'http://192.168.1.5:8001',
                    prefixIcon: const Icon(Icons.dns_rounded),
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) {
                    if (_reachable != null) setState(() => _reachable = null);
                  },
                  onSubmitted: (_) => _save(),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: _saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.check_rounded),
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
                if (_reachable != null) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(
                        _reachable!
                            ? Icons.check_circle_rounded
                            : Icons.error_outline_rounded,
                        size: 18,
                        color: _reachable! ? Colors.green : cs.error,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _reachable!
                              ? l.readAlongServerConnected
                              : l.readAlongServerUnreachable,
                          style: tt.bodyMedium?.copyWith(
                            color: _reachable! ? Colors.green : cs.error,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.lock_open_rounded,
                          size: 18, color: cs.primary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          l.readAlongServerNoAuthNote,
                          style: tt.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant, height: 1.4),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}
