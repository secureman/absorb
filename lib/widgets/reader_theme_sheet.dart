import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../models/reader_theme.dart';
import '../services/reader_theme_service.dart';

/// Bottom sheet for picking a read-along reader theme (Dusk / Midnight /
/// Parchment / Snow / Forest), ported from Transcriber's `ThemeSheet`.
/// Tapping a row switches the active theme via [ReaderThemeService] (which
/// persists the choice) and dismisses the sheet.
Future<void> showReaderThemeSheet(BuildContext context) async {
  final l = AppLocalizations.of(context)!;
  final cs = Theme.of(context).colorScheme;
  final tt = Theme.of(context).textTheme;
  await showModalBottomSheet(
    context: context,
    useSafeArea: true,
    backgroundColor: cs.surfaceContainerHigh,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetCtx) => ListenableBuilder(
      listenable: ReaderThemeService(),
      builder: (context, _) {
        final selected = ReaderThemeService().type;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: cs.onSurface.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 4),
                  child: Text(
                    l.readAlongReaderTheme,
                    style: tt.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 12),
                  child: Text(
                    l.readAlongReaderThemeSubtitle,
                    style: tt.bodySmall
                        ?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ),
                for (final type in ReaderThemeType.values)
                  _ThemeRow(
                    data: ReaderThemeData.all[type]!,
                    isSelected: type == selected,
                    darkLabel: l.readAlongThemeDark,
                    lightLabel: l.readAlongThemeLight,
                    onTap: () async {
                      await ReaderThemeService().set(type);
                      if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
                    },
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _ThemeRow extends StatelessWidget {
  const _ThemeRow({
    required this.data,
    required this.isSelected,
    required this.darkLabel,
    required this.lightLabel,
    required this.onTap,
  });

  final ReaderThemeData data;
  final bool isSelected;
  final String darkLabel;
  final String lightLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(
          children: [
            // 2-stripe preview swatch: background on the left, highlight on
            // the right. Border is the app accent when selected.
            Container(
              width: 44,
              height: 30,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: isSelected
                      ? cs.primary
                      : cs.onSurface.withValues(alpha: 0.12),
                  width: isSelected ? 2.5 : 1,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Row(
                children: [
                  Expanded(child: Container(color: data.swatch)),
                  Expanded(child: Container(color: data.highlightBg)),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    data.name,
                    style: tt.bodyLarge?.copyWith(
                      fontWeight:
                          isSelected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    data.isDark ? darkLabel : lightLabel,
                    style: tt.bodySmall
                        ?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            if (isSelected)
              Icon(Icons.check_rounded, size: 20, color: cs.primary),
          ],
        ),
      ),
    );
  }
}
