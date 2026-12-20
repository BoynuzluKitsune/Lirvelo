import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/motion_switcher.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

class MultiSelectActionBar extends ConsumerWidget {
  const MultiSelectActionBar({
    super.key,
    required this.selectedCount,
    required this.totalCount,
    required this.onClear,
    required this.onToggleSelectAll,
    this.onAddToFavorites,
    this.onAddToPlaylist,
    this.onAddToQueue,
    this.onRemoveFromPlaylist,
  });

  final int selectedCount;
  final int totalCount;
  final VoidCallback onClear;
  final VoidCallback onToggleSelectAll;
  final VoidCallback? onAddToFavorites;
  final VoidCallback? onAddToPlaylist;
  final VoidCallback? onAddToQueue;
  final VoidCallback? onRemoveFromPlaylist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final allSelected = totalCount > 0 && selectedCount >= totalCount;
    final motion = LirveloMotionSpec.of(context);
    return AnimatedSize(
      duration: motion.spatialMotionEnabled
          ? motion.durationFast
          : Duration.zero,
      curve: LirveloMotionSpec.curveStandard,
      child: Container(
        key: const Key('multi_select_action_bar'),
        decoration: BoxDecoration(
          color: tokens.surfaceColor,
          border: Border(
            bottom: BorderSide(
              color: tokens.borderColor.withValues(alpha: 0.7),
              width: 0.75,
            ),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            IconButton(
              key: const Key('multiselect_clear_btn'),
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded, color: tokens.textColor),
              onPressed: onClear,
              tooltip: strings.clearSelection,
            ),
            Expanded(
              child: MotionSwitcher(
                duration: motion.fastFade,
                child: Align(
                  key: ValueKey(selectedCount),
                  alignment: Alignment.centerLeft,
                  child: Text(
                    strings.selectedCount(selectedCount),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tokens.displayStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: tokens.textColor,
                    ),
                  ),
                ),
              ),
            ),
            TextButton(
              key: const Key('multiselect_select_all_btn'),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: tokens.accentColor,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: onToggleSelectAll,
              child: Text(
                allSelected ? strings.clearSelection : strings.selectAll,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (onAddToFavorites != null)
              IconButton(
                key: const Key('multiselect_fav_btn'),
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  ActionIcons.favoriteOn,
                  color: tokens.secondaryAccentColor,
                ),
                onPressed: onAddToFavorites,
                tooltip: strings.addToFavorites,
              ),
            if (onAddToQueue != null)
              IconButton(
                key: const Key('multiselect_queue_btn'),
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.queue_rounded, color: tokens.textColor),
                onPressed: onAddToQueue,
                tooltip: strings.addToQueue,
              ),
            if (onAddToPlaylist != null)
              IconButton(
                key: const Key('library_multiselect_add_playlist_btn'),
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  ActionIcons.addToPlaylist,
                  color: tokens.accentColor,
                ),
                onPressed: onAddToPlaylist,
                tooltip: strings.addToPlaylist,
              ),
            if (onRemoveFromPlaylist != null)
              IconButton(
                key: const Key('multiselect_remove_playlist_btn'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.remove_circle_outline_rounded,
                  color: Colors.redAccent,
                ),
                onPressed: onRemoveFromPlaylist,
                tooltip: strings.removeFromPlaylist,
              ),
          ],
        ),
      ),
    );
  }
}
