import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:lirvelo/ui/components/record_print.dart';
import 'package:lirvelo/ui/components/waveform_seekbar.dart';
import 'package:material_ui/material_ui.dart';

/// Maps a theme [LirveloCornerStyle] to the corresponding [CoverCornerStyle].
CoverCornerStyle coverCornerStyleFor(LirveloCornerStyle style) =>
    switch (style) {
      LirveloCornerStyle.sharp => CoverCornerStyle.sharp,
      LirveloCornerStyle.soft => CoverCornerStyle.soft,
      LirveloCornerStyle.rounded => CoverCornerStyle.rounded,
    };

/// Single-source write helper keeping `themeControllerProvider` and
/// `appSettingsProvider` corner style values in sync across mobile & desktop.
Future<void> applyCornerStyle(WidgetRef ref, LirveloCornerStyle style) async {
  final themeCtrl = ref.read(themeControllerProvider.notifier);
  final settingsCtrl = ref.read(appSettingsProvider.notifier);
  await Future.wait([
    themeCtrl.setCornerStyle(style),
    settingsCtrl.setCoverCornerStyle(coverCornerStyleFor(style)),
  ]);
}

/// Single-source write helper keeping list density and `compactListMode`
/// synchronized across mobile & desktop.
Future<void> applyListDensity(WidgetRef ref, ListDensity density) async {
  final themeCtrl = ref.read(themeControllerProvider.notifier);
  final settingsCtrl = ref.read(appSettingsProvider.notifier);
  await Future.wait([
    settingsCtrl.setListDensity(density),
    themeCtrl.setCompactListMode(density == ListDensity.compact),
  ]);
}

/// Single-source write helper keeping Now Playing backdrop intensity and
/// `useDynamicCoverGlow` synchronized across mobile & desktop.
Future<void> applyNowPlayingBgEffect(
  WidgetRef ref,
  NowPlayingBgEffect effect,
) async {
  final themeCtrl = ref.read(themeControllerProvider.notifier);
  final settingsCtrl = ref.read(appSettingsProvider.notifier);
  await Future.wait([
    settingsCtrl.setNowPlayingBgEffect(effect),
    themeCtrl.setUseDynamicCoverGlow(effect != NowPlayingBgEffect.off),
  ]);
}

/// Shared option descriptors used by both mobile & desktop settings.
List<(LirveloCornerStyle, String)> cornerStyleOptions(AppStrings strings) => [
  (LirveloCornerStyle.sharp, strings.cornerStyleSharp),
  (LirveloCornerStyle.soft, strings.cornerStyleSoft),
  (LirveloCornerStyle.rounded, strings.cornerStyleRounded),
];

List<(ListDensity, String)> listDensityOptions(AppStrings strings) => [
  (ListDensity.compact, strings.densityOptionCompact),
  (ListDensity.normal, strings.densityOptionNormal),
  (ListDensity.comfortable, strings.densityOptionComfortable),
];

List<(NowPlayingBgEffect, String)> nowPlayingBgEffectOptions(
  AppStrings strings,
) => [
  (NowPlayingBgEffect.off, strings.modeOff),
  (NowPlayingBgEffect.subtle, strings.nowPlayingBgSubtle),
  (NowPlayingBgEffect.rich, strings.nowPlayingBgRich),
];

List<(AnimationSpeed, String)> animationSpeedOptions(
  AppStrings strings, {
  bool desktop = false,
}) => [
  (AnimationSpeed.fast, strings.animationSpeedFast),
  (
    AnimationSpeed.normal,
    desktop ? strings.desktopAnimNormal : strings.densityOptionNormal,
  ),
  (AnimationSpeed.relaxed, strings.animationSpeedRelaxed),
  (AnimationSpeed.off, desktop ? strings.desktopAnimOff : strings.modeOff),
];

List<(ProgressBarStyle, String)> progressBarStyleOptions(
  AppStrings strings, {
  bool desktop = false,
}) => [
  (
    ProgressBarStyle.thinLine,
    desktop ? strings.desktopProgressThin : strings.seekbarLineShort,
  ),
  (
    ProgressBarStyle.waveform,
    desktop ? strings.desktopProgressWave : strings.seekbarWaveform,
  ),
  (
    ProgressBarStyle.squiggly,
    desktop ? strings.desktopProgressSquiggle : strings.seekbarSquiggly,
  ),
  (
    ProgressBarStyle.segmented,
    desktop ? strings.desktopProgressSegmented : strings.seekbarSegmented,
  ),
  (
    ProgressBarStyle.analogRuler,
    desktop ? strings.desktopProgressRuler : strings.seekbarAnalogRuler,
  ),
];

List<(bool, String)> surfaceFinishOptions(AppStrings strings) => [
  (false, strings.surfaceFinishMatte),
  (true, strings.surfaceFinishGlass),
];

/// Compact, static live preview strip shared across Appearance Settings,
/// Theme Gallery, and Desktop Settings.
///
/// Reacts immediately to [tokens] changes without tickers, `BackdropFilter`,
/// dynamic cover extraction, or playback state mutations.
class AppearanceLivePreviewStrip extends StatelessWidget {
  const AppearanceLivePreviewStrip({
    super.key,
    required this.tokens,
    required this.strings,
  });

  final LirveloThemeTokens tokens;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final palette = LirveloThemePalette.findById(tokens.packId);
    final finishLabel = tokens.useLiquidGlass
        ? strings.surfaceFinishGlass
        : strings.surfaceFinishMatte;

    return Container(
      key: const Key('appearance_live_preview_strip'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: tokens.surfaceColor,
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        border: Border.all(
          color: tokens.borderColor.withValues(alpha: 0.78),
          width: 0.9,
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -38,
            top: -12,
            bottom: -12,
            child: ExcludeSemantics(
              child: Opacity(
                opacity: tokens.isLight ? 0.72 : 0.88,
                child: Center(
                  child: RecordPrint(
                    size: 120,
                    label: tokens.accentColor,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                strings.desktopPreviewLabel.toUpperCase(),
                style: tokens.bodyStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                  color: tokens.accentColor,
                ),
              ),
              Text(
                '${palette.wadaNumber} · ${strings.themeName(palette.id)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tokens.bodyStyle(
                  fontSize: 11.5,
                  color: tokens.subtextColor,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: tokens.elevatedSurfaceColor,
                  borderRadius: BorderRadius.circular(tokens.radiusSm),
                  border: Border.all(
                    color: tokens.borderColor.withValues(alpha: 0.7),
                    width: 0.75,
                  ),
                ),
                child: Text(
                  finishLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tokens.bodyStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: tokens.useLiquidGlass
                        ? tokens.accentColor
                        : tokens.subtextColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(tokens.controlRadius),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [tokens.accentColor, tokens.secondaryAccentColor],
                  ),
                ),
                child: Icon(
                  Icons.music_note_rounded,
                  size: 20,
                  color: tokens.onAccentColor,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Midnight Signal',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tokens.displayStyle(
                            color: tokens.textColor,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (tokens.showFormatBadges)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.elevatedSurfaceColor,
                              borderRadius: BorderRadius.circular(
                                tokens.radiusSm.clamp(2.0, 6.0),
                              ),
                              border: Border.all(
                                color: tokens.borderColor,
                                width: 0.75,
                              ),
                            ),
                            child: Text(
                              'FLAC',
                              style: tokens.bodyStyle(
                                color: tokens.subtextColor,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: StaticProgressBarPreview(
                            style: tokens.progressBarStyle,
                            progress: 0.62,
                            tokens: tokens,
                            height: 16,
                          ),
                        ),
                        if (tokens.showTrackDuration) ...[
                          const SizedBox(width: 8),
                          Text(
                            '3:42',
                            style: tokens.bodyStyle(
                              fontSize: 10.5,
                              fontFeatures: kTabularFigures,
                              color: tokens.subtextColor,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: tokens.accentColor,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  ActionIcons.play,
                  size: 18,
                  color: tokens.onAccentColor,
                ),
              ),
            ],
          ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Reusable static preview of any [ProgressBarStyle] with zero idle tickers.
class StaticProgressBarPreview extends StatelessWidget {
  const StaticProgressBarPreview({
    super.key,
    required this.style,
    required this.tokens,
    this.progress = 0.62,
    this.height = 18,
  });

  final ProgressBarStyle style;
  final LirveloThemeTokens tokens;
  final double progress;
  final double height;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: style == ProgressBarStyle.squiggly
          ? SquigglyProgressPainter.minimumHeight().clamp(height, 28.0)
          : height,
      child: CustomPaint(
        painter: style == ProgressBarStyle.squiggly
            ? SquigglyProgressPainter(
                progress: progress,
                amplitudeFactor: 1,
                activeColor: tokens.accentColor,
                inactiveColor: tokens.borderColor.withValues(alpha: 0.6),
              )
            : _StaticPreviewProgressPainter(
                style: style,
                progress: progress,
                tokens: tokens,
              ),
      ),
    );
  }
}

/// Unified modal bottom sheet comparing all 5 [ProgressBarStyle] modes at
/// identical horizontal width (Board 09-2).
Future<void> showProgressBarStyleSheet({
  required BuildContext context,
  required WidgetRef ref,
  required AppStrings strings,
  required LirveloThemeTokens tokens,
}) {
  return showMotionBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: tokens.surfaceColor,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(tokens.radiusLg),
      ),
    ),
    builder: (sheetCtx) => SafeArea(
      top: false,
      child: SingleChildScrollView(
        key: const Key('progress_bar_style_sheet'),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Consumer(
          builder: (_, sheetRef, _) {
            final current = sheetRef.watch(
              themeControllerProvider.select((s) => s.progressBarStyle),
            );
            final styles = ProgressBarStyle.values;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                  child: Text(
                    strings.seekbarTitle,
                    style: tokens.displayStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                      color: tokens.textColor,
                    ),
                  ),
                ),
                for (var i = 0; i < styles.length; i++) ...[
                  if (i > 0 &&
                      styles[i] != current &&
                      styles[i - 1] != current)
                    Divider(
                      height: 1,
                      thickness: 0.6,
                      indent: 4,
                      endIndent: 4,
                      color: tokens.borderColor.withValues(alpha: 0.35),
                    ),
                  Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: styles[i] == current ? 3 : 1,
                    ),
                    child: _ProgressBarOptionRow(
                      style: styles[i],
                      selected: styles[i] == current,
                      tokens: tokens,
                      label: strings.progressBarStyleLabel(styles[i]),
                      onTap: () {
                        unawaited(HapticFeedback.selectionClick());
                        unawaited(
                          sheetRef
                              .read(themeControllerProvider.notifier)
                              .setProgressBarStyle(styles[i]),
                        );
                        Navigator.pop(sheetCtx);
                      },
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    ),
  );
}

class _ProgressBarOptionRow extends StatelessWidget {
  const _ProgressBarOptionRow({
    required this.style,
    required this.selected,
    required this.tokens,
    required this.label,
    required this.onTap,
  });

  final ProgressBarStyle style;
  final bool selected;
  final LirveloThemeTokens tokens;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(tokens.radiusMd);
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected
            ? tokens.accentColor.withValues(alpha: 0.12)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: selected
              ? BorderSide(
                  color: tokens.accentColor.withValues(alpha: 0.75),
                  width: 1.25,
                )
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('progress_bar_option_${style.name}'),
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w600,
                          color: selected
                              ? tokens.accentColor
                              : tokens.textColor,
                        ),
                      ),
                      const SizedBox(height: 6),
                      StaticProgressBarPreview(
                        style: style,
                        tokens: tokens,
                        progress: 0.58,
                        height: 18,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Icon(
                  selected
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 20,
                  color: selected
                      ? tokens.accentColor
                      : tokens.subtextColor.withValues(alpha: 0.65),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StaticPreviewProgressPainter extends CustomPainter {
  const _StaticPreviewProgressPainter({
    required this.style,
    required this.progress,
    required this.tokens,
  });

  final ProgressBarStyle style;
  final double progress;
  final LirveloThemeTokens tokens;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final activeX = (size.width * progress).clamp(0.0, size.width);
    final activePaint = Paint()
      ..color = tokens.accentColor
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    final trackPaint = Paint()
      ..color = tokens.borderColor.withValues(alpha: 0.75)
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;

    switch (style) {
      case ProgressBarStyle.analogRuler:
        paintAnalogRuler(
          canvas: canvas,
          size: size,
          fraction: progress,
          playedColor: tokens.accentColor,
          remainingColor: tokens.subtextColor.withValues(alpha: 0.35),
          cursorColor: tokens.textColor,
        );
      case ProgressBarStyle.segmented:
        const segments = 14;
        final gap = 3.0;
        final segW = (size.width - gap * (segments - 1)) / segments;
        for (var i = 0; i < segments; i++) {
          final x = i * (segW + gap);
          final filled = (i + 0.5) / segments <= progress;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, cy - 2, segW, 4),
              const Radius.circular(2),
            ),
            Paint()
              ..color = filled
                  ? tokens.accentColor
                  : tokens.borderColor.withValues(alpha: 0.65),
          );
        }
      case ProgressBarStyle.waveform:
        const bars = 20;
        final step = size.width / bars;
        for (var i = 0; i < bars; i++) {
          final x = i * step + step * 0.5;
          final amp = 0.35 + 0.6 * ((i * 7 + 3) % 5) / 4.0;
          final h = size.height * amp * 0.8;
          canvas.drawLine(
            Offset(x, cy - h / 2),
            Offset(x, cy + h / 2),
            Paint()
              ..color = x <= activeX
                  ? tokens.accentColor
                  : tokens.borderColor.withValues(alpha: 0.75)
              ..strokeWidth = 2.0
              ..strokeCap = StrokeCap.round,
          );
        }
      case ProgressBarStyle.squiggly:
        final path = Path()..moveTo(0, cy);
        const step = 8.0;
        for (var x = 0.0; x < activeX; x += step) {
          final next = (x + step).clamp(0.0, activeX);
          final mid = (x + next) / 2;
          final up = ((x ~/ step).isEven) ? -2.8 : 2.8;
          path.quadraticBezierTo(mid, cy + up, next, cy);
        }
        canvas.drawPath(
          path,
          Paint()
            ..color = tokens.accentColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0
            ..strokeCap = StrokeCap.round,
        );
        canvas.drawLine(Offset(activeX, cy), Offset(size.width, cy), trackPaint);
        canvas.drawCircle(Offset(activeX, cy), 3.2, Paint()..color = tokens.accentColor);
      case ProgressBarStyle.thinLine:
        canvas.drawLine(Offset(0, cy), Offset(size.width, cy), trackPaint);
        canvas.drawLine(Offset(0, cy), Offset(activeX, cy), activePaint);
        canvas.drawCircle(Offset(activeX, cy), 3.5, Paint()..color = tokens.accentColor);
    }
  }

  @override
  bool shouldRepaint(covariant _StaticPreviewProgressPainter oldDelegate) =>
      oldDelegate.style != style ||
      oldDelegate.progress != progress ||
      oldDelegate.tokens != tokens;
}

/// Cohesive Sanzo Wada palette card shared by mobile `ThemeGalleryScreen`
/// and Windows `DesktopSettings`.
///
/// Displays background, surface, and accent swatches (plus the full 4-color
/// plate bar), a clear selected accent border + check badge, and a distinct
/// outer keyboard focus ring. Zero tickers, zero `BackdropFilter`, zero
/// color extraction.
class WadaPaletteCard extends StatefulWidget {
  const WadaPaletteCard({
    super.key,
    required this.palette,
    required this.tokens,
    required this.strings,
    required this.selected,
    required this.onSelect,
    this.compact = false,
  });

  final LirveloThemePalette palette;
  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final bool selected;
  final VoidCallback onSelect;
  final bool compact;

  @override
  State<WadaPaletteCard> createState() => _WadaPaletteCardState();
}

class _WadaPaletteCardState extends State<WadaPaletteCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final brightness = widget.tokens.isLight
        ? Brightness.light
        : Brightness.dark;
    final preview = widget.palette.forBrightness(brightness);
    final radius = widget.tokens.cardRadius;
    final name = widget.strings.themeName(widget.palette.id);

    return RepaintBoundary(
      child: Semantics(
        button: true,
        selected: widget.selected,
        label: '${widget.palette.wadaNumber} $name',
        child: Container(
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius + 3),
            border: _focused
                ? Border.all(color: widget.tokens.textColor, width: 2.0)
                : Border.all(color: Colors.transparent, width: 2.0),
          ),
          child: Material(
            color: preview.backgroundColor,
            borderRadius: BorderRadius.circular(radius),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              borderRadius: BorderRadius.circular(radius),
              onFocusChange: (focused) {
                if (mounted && _focused != focused) {
                  setState(() => _focused = focused);
                }
              },
              onTap: widget.onSelect,
              child: Container(
                constraints: BoxConstraints(
                  minHeight: widget.compact ? 32 : 48,
                  minWidth: widget.compact ? 32 : 48,
                ),
                padding: EdgeInsets.all(widget.compact ? 9 : 11),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(
                    color: widget.selected
                        ? preview.accentColor
                        : preview.borderColor,
                    width: widget.selected ? 2.2 : 1.0,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 4-Color Sanzo Wada Swatch Bar
                    ClipRRect(
                      borderRadius: BorderRadius.circular(
                        widget.tokens.radiusSm.clamp(2.0, 8.0),
                      ),
                      child: Container(
                        height: widget.compact ? 14 : 20,
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: preview.borderColor.withValues(alpha: 0.8),
                            width: 0.75,
                          ),
                        ),
                        child: Row(
                          children: [
                            for (final swatch
                                in widget.palette.paletteSwatches)
                              Expanded(child: Container(color: swatch)),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(height: widget.compact ? 6 : 8),

                    // Background, Surface, Accent Swatches + Plate Number + Check Badge
                    Row(
                      children: [
                        _MiniRoleSwatch(
                          color: preview.backgroundColor,
                          borderColor: preview.borderColor,
                        ),
                        const SizedBox(width: 3),
                        _MiniRoleSwatch(
                          color: preview.surfaceColor,
                          borderColor: preview.borderColor,
                        ),
                        const SizedBox(width: 3),
                        _MiniRoleSwatch(
                          color: preview.accentColor,
                          borderColor: preview.borderColor,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            widget.palette.wadaNumber,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              fontFeatures: kTabularFigures,
                              color: preview.accentColor,
                            ),
                          ),
                        ),
                        if (widget.selected)
                          Icon(
                            Icons.check_circle_rounded,
                            size: widget.compact ? 15 : 17,
                            color: preview.accentColor,
                          ),
                      ],
                    ),
                    SizedBox(height: widget.compact ? 5 : 8),

                    // Theme Title in its own Display Font
                    Text(
                      name,
                      maxLines: widget.compact ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: preview.displayStyle(
                        fontSize: widget.compact ? 12.5 : 14,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                        color: preview.textColor,
                      ),
                    ),
                    if (!widget.compact) ...[
                      const SizedBox(height: 3),
                      Text(
                        widget.strings.themeMood(widget.palette.id),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: preview.bodyStyle(
                          fontSize: 10.5,
                          height: 1.22,
                          color: preview.subtextColor,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        widget.palette.fontPairingLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                          color: preview.accentColor.withValues(alpha: 0.9),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MiniRoleSwatch extends StatelessWidget {
  const _MiniRoleSwatch({required this.color, required this.borderColor});

  final Color color;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(
          color: borderColor.withValues(alpha: 0.9),
          width: 0.75,
        ),
      ),
    );
  }
}
