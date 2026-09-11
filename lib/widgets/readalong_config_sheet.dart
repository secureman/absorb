import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/readalong_api_client.dart';
import 'overlay_toast.dart';

/// Small bottom sheet for configuring the self-hosted audiobook-server URL
/// that backs read-along transcription. The URL is stored in Absorb's
/// scoped-prefs store (per account) via [ReadAlongApiClient], so there is no
/// separate login handshake to build - the server itself is unauthenticated
/// for its transcribe/VTT routes.
Future<void> showReadAlongConfigSheet(BuildContext context) async {
  final client = ReadAlongApiClient();
  final controller = TextEditingController(
    text: await client.getServerUrl() ?? '',
  );
  final l = AppLocalizations.of(context)!;
  final cs = Theme.of(context).colorScheme;

  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: cs.surfaceContainerHigh,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetCtx) => Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        top: 12,
        bottom: MediaQuery.viewInsetsOf(sheetCtx).bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: cs.onSurface.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              l.readAlongServerUrlTitle,
              style: Theme.of(sheetCtx)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            Text(
              l.readAlongServerUrlHint,
              style: Theme.of(sheetCtx)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              autofocus: true,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                hintText: 'http://192.168.1.5:8001',
                prefixIcon: const Icon(Icons.dns_rounded),
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
              onSubmitted: (_) => _save(sheetCtx, controller),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => _save(sheetCtx, controller),
              icon: const Icon(Icons.check_rounded),
              label: Text(l.save),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> _save(BuildContext context, TextEditingController controller) async {
  final l = AppLocalizations.of(context)!;
  await ReadAlongApiClient().setServerUrl(controller.text);
  if (!context.mounted) return;
  showOverlayToast(context, l.readAlongServerUrlSaved,
      icon: Icons.check_circle_outline_rounded);
  Navigator.of(context).pop();
}