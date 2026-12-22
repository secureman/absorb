import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../services/readalong_settings.dart';
import 'overlay_toast.dart';

/// Small bottom sheet asking for the Groq API key that read-along
/// transcription needs.
Future<void> showReadAlongConfigSheet(BuildContext context) async {
  final controller = TextEditingController(
    text: await ReadAlongSettings.getApiKey() ?? '',
  );
  if (!context.mounted) return;
  final l = AppLocalizations.of(context)!;
  final cs = Theme.of(context).colorScheme;

  Future<void> save(BuildContext sheetContext) async {
    await ReadAlongSettings.setApiKey(controller.text);
    if (!sheetContext.mounted) return;
    showOverlayToast(sheetContext, l.readAlongServerUrlSaved,
        icon: Icons.check_circle_outline_rounded);
    Navigator.of(sheetContext).pop();
  }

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
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                hintText: 'gsk_...',
                prefixIcon: const Icon(Icons.key_rounded),
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
              onSubmitted: (_) => save(sheetCtx),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => save(sheetCtx),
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
