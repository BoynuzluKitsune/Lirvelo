import 'package:lirvelo/ui/components/motion_tween.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

/// Fixed-slot circular selection badge for multi-select track rows.
class TrackSelectionBadge extends StatelessWidget {
  const TrackSelectionBadge({
    super.key,
    required this.isSelected,
    required this.tokens,
    this.padding = const EdgeInsets.only(right: 12),
  });

  final bool isSelected;
  final LirveloThemeTokens tokens;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: MotionSelectionSurface(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: isSelected ? tokens.accentColor : Colors.transparent,
          border: Border.all(
            color: isSelected ? tokens.accentColor : tokens.borderColor,
            width: 1.5,
          ),
        ),
        alignment: Alignment.center,
        child: isSelected
            ? Icon(Icons.check_rounded, size: 14, color: tokens.onAccentColor)
            : null,
      ),
    );
  }
}
