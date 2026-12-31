import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:material_ui/material_ui.dart';

/// Unified thumb-friendly modal bottom sheet listing all 5 [NowPlayingStyle]
/// options with layout thumbnails, titles, 1-line subtitles, and radio/check
/// selection states.
void showNowPlayingStyleSheet({
  required BuildContext context,
  required WidgetRef ref,
  required AppStrings strings,
  required LirveloThemeTokens tokens,
}) {
  showMotionBottomSheet<void>(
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
        key: const Key('now_playing_style_sheet'),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        child: Consumer(
          builder: (_, sheetRef, _) {
            final current = sheetRef.watch(
              appSettingsProvider.select((s) => s.nowPlayingStyle),
            );
            final styles = NowPlayingStyle.values;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                  child: Text(
                    strings.playerStyleSheetTitle,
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
                    child: _UnifiedStyleOptionRow(
                      style: styles[i],
                      selected: styles[i] == current,
                      tokens: tokens,
                      strings: strings,
                      onTap: () {
                        unawaited(HapticFeedback.selectionClick());
                        unawaited(
                          sheetRef
                              .read(appSettingsProvider.notifier)
                              .setNowPlayingStyle(styles[i]),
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

class _UnifiedStyleOptionRow extends StatelessWidget {
  const _UnifiedStyleOptionRow({
    required this.style,
    required this.selected,
    required this.tokens,
    required this.strings,
    required this.onTap,
  });

  final NowPlayingStyle style;
  final bool selected;
  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(tokens.radiusMd);
    return Semantics(
      button: true,
      selected: selected,
      label:
          '${strings.nowPlayingStyleName(style)}, ${strings.nowPlayingStyleShortDesc(style)}',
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
          key: Key('now_playing_style_option_${style.name}'),
          borderRadius: radius,
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  NowPlayingStylePreviewThumbnail(
                    style: style,
                    tokens: tokens,
                    width: 42,
                    height: 30,
                    selected: selected,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          strings.nowPlayingStyleName(style),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tokens.displayStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: selected
                                ? tokens.accentColor
                                : tokens.textColor,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          strings.nowPlayingStyleShortDesc(style),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tokens.bodyStyle(
                            fontSize: 12,
                            color: tokens.subtextColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  if (selected)
                    Container(
                      key: Key('now_playing_style_check_${style.name}'),
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: tokens.accentColor,
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: tokens.onAccentColor,
                      ),
                    )
                  else
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: tokens.borderColor,
                          width: 1.5,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Lightweight showcase selector for [NowPlayingStyle].
///
/// Renders pure Canvas artwork schematics and phone/desktop frame mockups from
/// [tokens] without instantiating audio players, image decoders, or tickers.
class NowPlayingStylePicker extends StatelessWidget {
  const NowPlayingStylePicker({
    super.key,
    required this.selected,
    required this.onSelected,
    required this.tokens,
    required this.strings,
    this.desktopShowcase = false,
  });

  final NowPlayingStyle selected;
  final ValueChanged<NowPlayingStyle> onSelected;
  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final bool desktopShowcase;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width =
            constraints.maxWidth.isFinite ? constraints.maxWidth : 360.0;
        if (desktopShowcase && width >= 580) {
          return _DesktopStyleShowcase(
            selected: selected,
            onSelected: onSelected,
            tokens: tokens,
            strings: strings,
          );
        }
        return _MobilePhoneFrameCarousel(
          selected: selected,
          onSelected: onSelected,
          tokens: tokens,
          strings: strings,
        );
      },
    );
  }
}

IconData _styleIcon(NowPlayingStyle style) => switch (style) {
  NowPlayingStyle.classic => ActionIcons.albumActive,
  NowPlayingStyle.fullBleed => Icons.crop_free_rounded,
  NowPlayingStyle.minimalFocus => Icons.crop_square_rounded,
  NowPlayingStyle.lyricsFirst => ActionIcons.lyricsFirst,
  NowPlayingStyle.ambientMesh => Icons.gradient_rounded,
};

class _DesktopStyleShowcase extends StatelessWidget {
  const _DesktopStyleShowcase({
    required this.selected,
    required this.onSelected,
    required this.tokens,
    required this.strings,
  });

  final NowPlayingStyle selected;
  final ValueChanged<NowPlayingStyle> onSelected;
  final LirveloThemeTokens tokens;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 11,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < NowPlayingStyle.values.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                _DesktopStyleOptionTile(
                  style: NowPlayingStyle.values[i],
                  selected: selected == NowPlayingStyle.values[i],
                  tokens: tokens,
                  strings: strings,
                  onTap: () => onSelected(NowPlayingStyle.values[i]),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          flex: 12,
          child: Container(
            key: const Key('now_playing_desktop_stage_preview'),
            decoration: BoxDecoration(
              color: tokens.backgroundColor,
              borderRadius: BorderRadius.circular(tokens.cardRadius),
              border: Border.all(
                color: tokens.borderColor.withValues(alpha: 0.85),
                width: 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: tokens.isLight ? 0.08 : 0.28,
                  ),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.elevatedSurfaceColor,
                    border: Border(
                      bottom: BorderSide(
                        color: tokens.borderColor.withValues(alpha: 0.65),
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      _WindowDot(tokens.borderColor),
                      const SizedBox(width: 5),
                      _WindowDot(tokens.borderColor),
                      const SizedBox(width: 5),
                      _WindowDot(tokens.borderColor),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          strings.nowPlayingStyleName(selected),
                          style: tokens.displayStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: tokens.textColor,
                          ),
                        ),
                      ),
                      Icon(
                        _styleIcon(selected),
                        size: 15,
                        color: tokens.accentColor,
                      ),
                    ],
                  ),
                ),
                AspectRatio(
                  aspectRatio: 16 / 10,
                  child: CustomPaint(
                    painter: _DesktopStageShowcasePainter(
                      style: selected,
                      tokens: tokens,
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _WindowDot extends StatelessWidget {
  const _WindowDot(this.color);

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 6,
      height: 6,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withValues(alpha: 0.9),
      ),
    );
  }
}

/// Compact static thumbnail illustrating one of the 5 [NowPlayingStyle] layouts.
///
/// Uses pure Canvas drawing with zero tickers, zero `BackdropFilter`, and zero
/// dynamic color extraction.
class NowPlayingStylePreviewThumbnail extends StatelessWidget {
  const NowPlayingStylePreviewThumbnail({
    super.key,
    required this.style,
    required this.tokens,
    this.width = 36,
    this.height = 24,
    this.selected = false,
  });

  final NowPlayingStyle style;
  final LirveloThemeTokens tokens;
  final double width;
  final double height;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(
      math.max(4.0, tokens.radiusSm * 0.6),
    );
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(
            color: selected
                ? tokens.accentColor
                : tokens.borderColor.withValues(alpha: 0.75),
            width: selected ? 1.3 : 0.75,
          ),
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: CustomPaint(
            painter: _CompactStyleThumbnailPainter(
              style: style,
              tokens: tokens,
            ),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
  }
}

class _CompactStyleThumbnailPainter extends CustomPainter {
  const _CompactStyleThumbnailPainter({
    required this.style,
    required this.tokens,
  });

  final NowPlayingStyle style;
  final LirveloThemeTokens tokens;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    final fg = tokens.textColor;
    final muted = tokens.subtextColor;
    final accent = tokens.accentColor;

    switch (style) {
      case NowPlayingStyle.classic:
        canvas.drawRect(rect, Paint()..color = tokens.backgroundColor);
        final art = h * 0.46;
        final ax = w * 0.30;
        final ay = h * 0.16;
        canvas.drawCircle(
          Offset(ax + art * 0.92, ay + art * 0.50),
          art * 0.44,
          Paint()..color = const Color(0xFF1A1E24),
        );
        canvas.drawCircle(
          Offset(ax + art * 0.92, ay + art * 0.50),
          art * 0.14,
          Paint()..color = accent,
        );
        _paintMiniAlbumArt(
          canvas,
          Rect.fromLTWH(ax, ay, art, art),
          math.max(1.5, h * 0.08),
        );
        _paintPillBar(canvas, w * 0.20, h * 0.78, w * 0.60, h * 0.07, muted.withValues(alpha: 0.45));
        _paintPillBar(canvas, w * 0.20, h * 0.78, w * 0.34, h * 0.07, accent);

      case NowPlayingStyle.fullBleed:
        canvas.drawRect(rect, Paint()..color = const Color(0xFF11141B));
        _paintMiniAlbumArt(
          canvas,
          Rect.fromLTWH(0, 0, w, h * 0.78),
          0,
        );
        canvas.drawRect(
          Rect.fromLTWH(0, h * 0.35, w, h * 0.65),
          Paint()
            ..shader = const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, Color(0xE80A0D12)],
            ).createShader(Rect.fromLTWH(0, h * 0.35, w, h * 0.65)),
        );
        _paintPillBar(canvas, w * 0.12, h * 0.66, w * 0.50, h * 0.09, const Color(0xFFF6F8FB));
        _paintPillBar(canvas, w * 0.12, h * 0.80, w * 0.30, h * 0.06, const Color(0xB3DCE3EC));

      case NowPlayingStyle.minimalFocus:
        canvas.drawRect(rect, Paint()..color = tokens.backgroundColor);
        final art = math.min(w, h) * 0.52;
        final artRect = Rect.fromCenter(
          center: Offset(w * 0.50, h * 0.38),
          width: art,
          height: art,
        );
        _paintMiniAlbumArt(canvas, artRect, math.max(1.5, art * 0.12));
        canvas.drawLine(
          Offset(w * 0.24, h * 0.74),
          Offset(w * 0.76, h * 0.74),
          Paint()
            ..color = fg.withValues(alpha: 0.25)
            ..strokeWidth = 0.8,
        );
        canvas.drawCircle(Offset(w * 0.50, h * 0.86), math.max(1.6, h * 0.08), Paint()..color = fg);

      case NowPlayingStyle.lyricsFirst:
        canvas.drawRect(rect, Paint()..color = tokens.backgroundColor);
        final art = math.min(w * 0.24, h * 0.42);
        _paintMiniAlbumArt(
          canvas,
          Rect.fromLTWH(w * 0.10, h * 0.16, art, art),
          math.max(1.5, art * 0.16),
        );
        for (var i = 0; i < 3; i++) {
          final isMid = i == 1;
          _paintPillBar(
            canvas,
            w * 0.40,
            h * (0.20 + i * 0.20),
            w * (isMid ? 0.50 : 0.36),
            h * (isMid ? 0.10 : 0.07),
            isMid ? accent : muted.withValues(alpha: 0.42),
          );
        }
        _paintPillBar(canvas, w * 0.10, h * 0.82, w * 0.80, h * 0.07, muted.withValues(alpha: 0.30));
        _paintPillBar(canvas, w * 0.10, h * 0.82, w * 0.44, h * 0.07, accent);

      case NowPlayingStyle.ambientMesh:
        canvas.drawRect(
          rect,
          Paint()
            ..shader = LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                const Color(0xFF1F182C),
                Color.lerp(const Color(0xFF281A24), accent, 0.24)!,
                const Color(0xFF121827),
              ],
            ).createShader(rect),
        );
        canvas.drawRect(
          rect,
          Paint()
            ..shader = RadialGradient(
              center: const Alignment(-0.25, -0.20),
              radius: 0.78,
              colors: [
                accent.withValues(alpha: 0.42),
                Colors.transparent,
              ],
            ).createShader(rect),
        );
        final art = math.min(w, h) * 0.46;
        final artRect = Rect.fromCenter(
          center: Offset(w * 0.50, h * 0.38),
          width: art,
          height: art,
        );
        _paintMiniAlbumArt(canvas, artRect, math.max(1.5, art * 0.16));
        _paintPillBar(canvas, w * 0.18, h * 0.72, w * 0.64, h * 0.16, const Color(0x880E121B));
        _paintPillBar(canvas, w * 0.26, h * 0.785, w * 0.30, h * 0.045, accent);
    }
  }

  @override
  bool shouldRepaint(covariant _CompactStyleThumbnailPainter oldDelegate) =>
      oldDelegate.style != style || oldDelegate.tokens != tokens;
}

/// Reusable selectable card for a [NowPlayingStyle].
///
/// Shows an accent border + check badge when [selected], and a clearly distinct
/// outer focus ring when focused via keyboard (`Tab`). Supports `Enter`/`Space`
/// activation through [InkWell]. Zero tickers, zero `BackdropFilter`, and zero
/// dynamic color extraction.
class NowPlayingStylePreviewCard extends StatefulWidget {
  const NowPlayingStylePreviewCard({
    super.key,
    required this.style,
    required this.selected,
    required this.tokens,
    required this.strings,
    required this.onTap,
    this.compact = false,
    this.horizontal = false,
    this.tapKey,
  });

  final NowPlayingStyle style;
  final bool selected;
  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final VoidCallback onTap;
  final bool compact;
  final bool horizontal;
  final Key? tapKey;

  @override
  State<NowPlayingStylePreviewCard> createState() =>
      _NowPlayingStylePreviewCardState();
}

class _NowPlayingStylePreviewCardState
    extends State<NowPlayingStylePreviewCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final style = widget.style;
    final selected = widget.selected;
    final tokens = widget.tokens;
    final strings = widget.strings;
    final radius = widget.horizontal ? tokens.controlRadius : tokens.radiusMd;
    final bezelColor = tokens.isLight
        ? const Color(0xFFE6E8EC)
        : const Color(0xFF15181E);

    final innerContent = widget.horizontal
        ? Row(
            children: [
              NowPlayingStylePreviewThumbnail(
                style: style,
                tokens: tokens,
                width: 44,
                height: 30,
                selected: selected,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      strings.nowPlayingStyleName(style),
                      style: tokens.displayStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: selected ? tokens.accentColor : tokens.textColor,
                      ),
                    ),
                    if (!widget.compact) ...[
                      const SizedBox(height: 2),
                      Text(
                        strings.nowPlayingStyleDesc(style),
                        style: tokens.bodyStyle(
                          fontSize: 11.5,
                          height: 1.25,
                          color: tokens.subtextColor,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 8),
                Icon(
                  Icons.check_circle_rounded,
                  size: 17,
                  color: tokens.accentColor,
                ),
              ],
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: widget.compact ? MainAxisSize.min : MainAxisSize.max,
            children: [
              AspectRatio(
                aspectRatio: widget.compact ? 9 / 10.5 : 9 / 12.2,
                child: Container(
                  padding: EdgeInsets.all(widget.compact ? 3.0 : 4.5),
                  decoration: BoxDecoration(
                    color: bezelColor,
                    borderRadius: BorderRadius.circular(
                      widget.compact ? 12 : 18,
                    ),
                    border: Border.all(
                      color: selected
                          ? tokens.accentColor.withValues(alpha: 0.78)
                          : tokens.borderColor.withValues(alpha: 0.75),
                      width: 1.0,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      widget.compact ? 9.0 : 13.5,
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        CustomPaint(
                          painter: _MobilePhoneMockupPainter(
                            style: style,
                            tokens: tokens,
                          ),
                        ),
                        Positioned(
                          top: widget.compact ? 3 : 5,
                          left: 0,
                          right: 0,
                          child: Center(
                            child: Container(
                              width: widget.compact ? 14 : 20,
                              height: 3,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.45),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                        ),
                        if (selected)
                          Positioned(
                            top: widget.compact ? 4 : 6,
                            right: widget.compact ? 4 : 6,
                            child: Container(
                              decoration: const BoxDecoration(
                                color: Color(0xCC0A0D12),
                                shape: BoxShape.circle,
                              ),
                              padding: const EdgeInsets.all(1.5),
                              child: Icon(
                                Icons.check_circle_rounded,
                                size: widget.compact ? 14 : 16,
                                color: tokens.accentColor,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              SizedBox(height: widget.compact ? 5 : 7),
              Text(
                strings.nowPlayingStyleName(style),
                maxLines: widget.compact ? 1 : null,
                overflow: widget.compact ? TextOverflow.ellipsis : null,
                style: tokens.displayStyle(
                  fontSize: widget.compact ? 11.0 : 12.5,
                  fontWeight: FontWeight.w700,
                  color: selected ? tokens.accentColor : tokens.textColor,
                ),
              ),
              if (!widget.compact) ...[
                const SizedBox(height: 2),
                Text(
                  strings.nowPlayingStyleDesc(style),
                  style: tokens.bodyStyle(
                    fontSize: 10.5,
                    height: 1.24,
                    color: tokens.subtextColor,
                  ),
                ),
              ],
            ],
          );

    return Semantics(
      button: true,
      selected: selected,
      label:
          '${strings.nowPlayingStyleName(style)}, ${strings.nowPlayingStyleDesc(style)}',
      child: Material(
        color: selected
            ? tokens.accentColor.withValues(alpha: 0.11)
            : tokens.surfaceColor,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: widget.tapKey ?? Key('now_playing_style_card_${style.name}'),
          onFocusChange: (focused) {
            if (mounted && _focused != focused) {
              setState(() => _focused = focused);
            }
          },
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(radius),
          child: Container(
            constraints: const BoxConstraints(
              minHeight: 48,
              minWidth: 48,
            ),
            padding: EdgeInsets.symmetric(
              horizontal: widget.horizontal ? 12 : (widget.compact ? 6 : 8),
              vertical: widget.horizontal ? 10 : (widget.compact ? 6 : 8),
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(
                color: selected
                    ? tokens.accentColor
                    : tokens.borderColor.withValues(alpha: 0.65),
                width: selected ? 1.8 : 0.75,
              ),
            ),
            foregroundDecoration: _focused
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(radius),
                    border: Border.all(color: tokens.textColor, width: 2.0),
                  )
                : null,
            child: innerContent,
          ),
        ),
      ),
    );
  }
}

class _DesktopStyleOptionTile extends StatelessWidget {
  const _DesktopStyleOptionTile({
    required this.style,
    required this.selected,
    required this.tokens,
    required this.strings,
    required this.onTap,
  });

  final NowPlayingStyle style;
  final bool selected;
  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return NowPlayingStylePreviewCard(
      style: style,
      selected: selected,
      tokens: tokens,
      strings: strings,
      onTap: onTap,
      horizontal: true,
    );
  }
}

class _MobilePhoneFrameCarousel extends StatelessWidget {
  const _MobilePhoneFrameCarousel({
    required this.selected,
    required this.onSelected,
    required this.tokens,
    required this.strings,
  });

  final NowPlayingStyle selected;
  final ValueChanged<NowPlayingStyle> onSelected;
  final LirveloThemeTokens tokens;
  final AppStrings strings;

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(12.0) / 12.0;
    final cardWidth = (128.0 * textScale.clamp(1.0, 1.15)).roundToDouble();

    return SingleChildScrollView(
      key: const Key('now_playing_style_carousel'),
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < NowPlayingStyle.values.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              SizedBox(
                width: cardWidth,
                child: _MobilePhoneStyleCard(
                  style: NowPlayingStyle.values[i],
                  selected: selected == NowPlayingStyle.values[i],
                  tokens: tokens,
                  strings: strings,
                  onTap: () => onSelected(NowPlayingStyle.values[i]),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MobilePhoneStyleCard extends StatelessWidget {
  const _MobilePhoneStyleCard({
    required this.style,
    required this.selected,
    required this.tokens,
    required this.strings,
    required this.onTap,
  });

  final NowPlayingStyle style;
  final bool selected;
  final LirveloThemeTokens tokens;
  final AppStrings strings;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return NowPlayingStylePreviewCard(
      style: style,
      selected: selected,
      tokens: tokens,
      strings: strings,
      onTap: onTap,
    );
  }
}

void _paintMiniAlbumArt(Canvas canvas, Rect rect, double radius) {
  final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
  canvas.save();
  canvas.clipRRect(rrect);

  canvas.drawRect(
    rect,
    Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        stops: [0.0, 0.52, 1.0],
        colors: [
          Color(0xFF1E264D),
          Color(0xFFC44B5C),
          Color(0xFFF2A65A),
        ],
      ).createShader(rect),
  );

  // Warm solar disc & sculptural sleeve wave echoing DesktopSleeve editions.
  final sunCenter = Offset(
    rect.left + rect.width * 0.70,
    rect.top + rect.height * 0.30,
  );
  canvas.drawCircle(
    sunCenter,
    rect.shortestSide * 0.22,
    Paint()..color = const Color(0xFFFFE7C2),
  );

  final wavePaint = Paint()
    ..color = const Color(0xCC1E264D)
    ..style = PaintingStyle.stroke
    ..strokeWidth = math.max(1.2, rect.shortestSide * 0.05);
  for (var i = 0; i < 4; i++) {
    final y = rect.top + rect.height * (0.56 + i * 0.11);
    final path = Path()
      ..moveTo(rect.left - 2, y)
      ..cubicTo(
        rect.left + rect.width * 0.34,
        y - rect.height * 0.14,
        rect.left + rect.width * 0.68,
        y + rect.height * 0.12,
        rect.right + 2,
        y - rect.height * 0.04,
      );
    canvas.drawPath(path, wavePaint);
  }

  canvas.restore();
  canvas.drawRRect(
    rrect,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75
      ..color = const Color(0x3DFFFFFF),
  );
}

void _paintPillBar(Canvas canvas, double x, double y, double w, double h, Color color) {
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(x, y, w, h),
      Radius.circular(h / 2),
    ),
    Paint()..color = color,
  );
}

class _MobilePhoneMockupPainter extends CustomPainter {
  const _MobilePhoneMockupPainter({
    required this.style,
    required this.tokens,
  });

  final NowPlayingStyle style;
  final LirveloThemeTokens tokens;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final fg = tokens.textColor;
    final muted = tokens.subtextColor;
    final accent = tokens.accentColor;

    switch (style) {
      case NowPlayingStyle.classic:
        canvas.drawRect(rect, Paint()..color = tokens.backgroundColor);
        canvas.drawRect(
          rect,
          Paint()
            ..shader = RadialGradient(
              center: const Alignment(0, -0.35),
              radius: 0.9,
              colors: [
                const Color(0xFFC44B5C).withValues(alpha: 0.24),
                Colors.transparent,
              ],
            ).createShader(rect),
        );
        final artSize = size.width * 0.56;
        final cx = size.width * 0.44;
        final top = size.height * 0.16;
        final discCenter = Offset(cx + artSize * 0.62, top + artSize * 0.5);
        canvas.drawCircle(
          discCenter,
          artSize * 0.43,
          Paint()..color = const Color(0xFF191C22),
        );
        canvas.drawCircle(
          discCenter,
          artSize * 0.30,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.7
            ..color = const Color(0x33FFFFFF),
        );
        canvas.drawCircle(discCenter, artSize * 0.13, Paint()..color = accent);
        _paintMiniAlbumArt(
          canvas,
          Rect.fromLTWH(cx - artSize * 0.5, top, artSize, artSize),
          7,
        );
        _paintPillBar(canvas, size.width * 0.14, size.height * 0.60, size.width * 0.46, 4.5, fg);
        _paintPillBar(canvas, size.width * 0.14, size.height * 0.65, size.width * 0.30, 3, muted.withValues(alpha: 0.65));
        _paintPillBar(canvas, size.width * 0.14, size.height * 0.74, size.width * 0.72, 2.5, muted.withValues(alpha: 0.32));
        _paintPillBar(canvas, size.width * 0.14, size.height * 0.74, size.width * 0.34, 2.5, accent);
        canvas.drawCircle(Offset(size.width * 0.5, size.height * 0.85), 8.5, Paint()..color = accent);

      case NowPlayingStyle.fullBleed:
        const deepCanvas = Color(0xFF140E16);
        canvas.drawRect(rect, Paint()..color = deepCanvas);
        final posterRect = Rect.fromLTWH(0, 0, size.width, size.height * 0.62);
        _paintMiniAlbumArt(canvas, posterRect, 0);
        canvas.drawRect(
          posterRect,
          Paint()
            ..shader = const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: [0.0, 0.25, 0.56, 0.84, 1.0],
              colors: [
                Color(0x9907090D),
                Color(0x1807090D),
                Color(0x2807090D),
                Color(0xCC140E16),
                deepCanvas,
              ],
            ).createShader(posterRect),
        );
        _paintPillBar(canvas, 10, size.height * 0.61, size.width * 0.26, 4, const Color(0x44FFFFFF));
        _paintPillBar(canvas, 10, size.height * 0.66, size.width * 0.62, 5.5, const Color(0xFFF8FAFC));
        _paintPillBar(canvas, 10, size.height * 0.72, size.width * 0.38, 3.2, const Color(0xCCD5DCE6));
        _paintPillBar(canvas, 10, size.height * 0.80, size.width - 20, 2.5, const Color(0x44FFFFFF));
        _paintPillBar(canvas, 10, size.height * 0.80, (size.width - 20) * 0.48, 2.5, accent);
        canvas.drawCircle(Offset(size.width * 0.5, size.height * 0.89), 8.5, Paint()..color = const Color(0xFFF8FAFC));

      case NowPlayingStyle.minimalFocus:
        final studioBg = tokens.isLight
            ? const Color(0xFFF4F1EB)
            : const Color(0xFF0A0B0D);
        canvas.drawRect(rect, Paint()..color = studioBg);
        _paintPillBar(canvas, 10, 14, 18, 5, fg.withValues(alpha: 0.35));
        final frameSize = size.width * 0.62;
        final frameRect = Rect.fromCenter(
          center: Offset(size.width * 0.5, size.height * 0.35),
          width: frameSize,
          height: frameSize,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(frameRect, const Radius.circular(4)),
          Paint()..color = tokens.surfaceColor,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(frameRect, const Radius.circular(4)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0
            ..color = fg.withValues(alpha: 0.26),
        );
        _paintMiniAlbumArt(canvas, frameRect.deflate(4), 2.5);
        _paintPillBar(canvas, 12, size.height * 0.60, 34, 2.5, muted.withValues(alpha: 0.55));
        canvas.drawLine(
          Offset(12, size.height * 0.64),
          Offset(size.width - 12, size.height * 0.64),
          Paint()
            ..color = fg.withValues(alpha: 0.16)
            ..strokeWidth = 0.8,
        );
        _paintPillBar(canvas, 12, size.height * 0.67, size.width * 0.56, 4.5, fg);
        _paintPillBar(canvas, 12, size.height * 0.72, size.width * 0.34, 3, muted.withValues(alpha: 0.65));
        canvas.drawLine(
          Offset(12, size.height * 0.80),
          Offset(size.width - 12, size.height * 0.80),
          Paint()
            ..color = fg.withValues(alpha: 0.22)
            ..strokeWidth = 1.2,
        );
        canvas.drawLine(
          Offset(12, size.height * 0.80),
          Offset(size.width * 0.48, size.height * 0.80),
          Paint()
            ..color = fg
            ..strokeWidth = 1.4,
        );
        canvas.drawCircle(Offset(size.width * 0.48, size.height * 0.80), 2.4, Paint()..color = accent);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset(size.width * 0.5, size.height * 0.89), width: 22, height: 15),
            const Radius.circular(3.5),
          ),
          Paint()..color = fg,
        );

      case NowPlayingStyle.lyricsFirst:
        canvas.drawRect(rect, Paint()..color = tokens.backgroundColor);
        _paintMiniAlbumArt(canvas, const Rect.fromLTWH(10, 14, 20, 20), 4);
        _paintPillBar(canvas, 34, 17, size.width * 0.40, 4, fg);
        _paintPillBar(canvas, 34, 24, size.width * 0.26, 2.5, muted.withValues(alpha: 0.65));
        _paintPillBar(canvas, 14, size.height * 0.29, size.width * 0.58, 3.5, muted.withValues(alpha: 0.34));
        _paintPillBar(canvas, 14, size.height * 0.36, size.width * 0.66, 3.5, muted.withValues(alpha: 0.42));
        _paintPillBar(canvas, 14, size.height * 0.44, size.width * 0.74, 5.5, accent);
        _paintPillBar(canvas, 14, size.height * 0.53, size.width * 0.60, 3.5, muted.withValues(alpha: 0.36));
        _paintPillBar(canvas, 14, size.height * 0.60, size.width * 0.50, 3.5, muted.withValues(alpha: 0.28));
        canvas.drawRect(
          Rect.fromLTWH(0, size.height * 0.74, size.width, size.height * 0.26),
          Paint()..color = tokens.surfaceColor.withValues(alpha: 0.92),
        );
        _paintPillBar(canvas, 10, size.height * 0.79, size.width - 20, 2.5, accent.withValues(alpha: 0.8));
        canvas.drawCircle(Offset(size.width * 0.5, size.height * 0.89), 7.5, Paint()..color = accent);

      case NowPlayingStyle.ambientMesh:
        canvas.drawRect(
          rect,
          Paint()
            ..shader = const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color(0xFF2B1C3D),
                Color(0xFF561F2D),
                Color(0xFF171E36),
              ],
            ).createShader(rect),
        );
        canvas.drawRect(
          rect,
          Paint()
            ..shader = RadialGradient(
              center: const Alignment(0, -0.32),
              radius: 0.65,
              colors: [
                const Color(0xFFF2A65A).withValues(alpha: 0.38),
                Colors.transparent,
              ],
            ).createShader(rect),
        );
        canvas.drawRect(rect, Paint()..color = const Color(0x6606080D));
        final artSize = size.width * 0.58;
        final artRect = Rect.fromCenter(
          center: Offset(size.width * 0.5, size.height * 0.34),
          width: artSize,
          height: artSize,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(artRect.inflate(3), const Radius.circular(10)),
          Paint()
            ..color = const Color(0x66E46B5C)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
        );
        _paintMiniAlbumArt(canvas, artRect, 6);
        final cardRect = RRect.fromRectAndRadius(
          Rect.fromLTWH(8, size.height * 0.60, size.width - 16, size.height * 0.33),
          const Radius.circular(9),
        );
        canvas.drawRRect(cardRect, Paint()..color = const Color(0xA60E121B));
        canvas.drawRRect(
          cardRect,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0
            ..color = const Color(0x28FFFFFF),
        );
        _paintPillBar(canvas, 15, size.height * 0.66, size.width * 0.50, 4.5, const Color(0xFFF6F8FB));
        _paintPillBar(canvas, 15, size.height * 0.72, size.width * 0.32, 2.8, const Color(0xBBD9E1EB));
        _paintPillBar(canvas, 15, size.height * 0.79, size.width - 30, 2.5, accent);
        canvas.drawCircle(Offset(size.width * 0.5, size.height * 0.87), 7, Paint()..color = const Color(0xFFF6F8FB));
    }
  }

  @override
  bool shouldRepaint(covariant _MobilePhoneMockupPainter oldDelegate) =>
      oldDelegate.style != style || oldDelegate.tokens != tokens;
}

class _DesktopStageShowcasePainter extends CustomPainter {
  const _DesktopStageShowcasePainter({
    required this.style,
    required this.tokens,
  });

  final NowPlayingStyle style;
  final LirveloThemeTokens tokens;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final fg = tokens.textColor;
    final muted = tokens.subtextColor;
    final accent = tokens.accentColor;

    switch (style) {
      case NowPlayingStyle.classic:
        canvas.drawRect(rect, Paint()..color = tokens.backgroundColor);
        final cx = size.width * 0.25;
        final artSize = size.height * 0.42;
        final artTop = size.height * 0.14;
        final discCenter = Offset(cx + artSize * 0.46, artTop + artSize * 0.5);
        canvas.drawCircle(discCenter, artSize * 0.42, Paint()..color = const Color(0xFF171A20));
        canvas.drawCircle(discCenter, artSize * 0.14, Paint()..color = accent);
        _paintMiniAlbumArt(
          canvas,
          Rect.fromLTWH(cx - artSize * 0.55, artTop, artSize, artSize),
          6,
        );
        _paintPillBar(canvas, cx - 44, size.height * 0.62, 88, 5, fg);
        _paintPillBar(canvas, cx - 28, size.height * 0.70, 56, 3, muted.withValues(alpha: 0.65));
        _paintPillBar(canvas, cx - 56, size.height * 0.78, 112, 2.5, muted.withValues(alpha: 0.3));
        _paintPillBar(canvas, cx - 56, size.height * 0.78, 52, 2.5, accent);
        canvas.drawCircle(Offset(cx, size.height * 0.88), 7.5, Paint()..color = fg);
        final lyricsCard = RRect.fromRectAndRadius(
          Rect.fromLTWH(size.width * 0.52, 16, size.width * 0.42, size.height - 32),
          const Radius.circular(8),
        );
        canvas.drawRRect(lyricsCard, Paint()..color = tokens.surfaceColor.withValues(alpha: 0.8));
        for (var i = 0; i < 5; i++) {
          _paintPillBar(
            canvas,
            size.width * 0.57,
            34 + i * 22.0,
            size.width * (i == 2 ? 0.30 : 0.24),
            i == 2 ? 5 : 3.5,
            i == 2 ? accent : muted.withValues(alpha: 0.4),
          );
        }

      case NowPlayingStyle.fullBleed:
        const deepCanvas = Color(0xFF160E18);
        canvas.drawRect(rect, Paint()..color = deepCanvas);
        final posterRect = Rect.fromLTWH(0, 0, size.width * 0.54, size.height);
        _paintMiniAlbumArt(canvas, posterRect, 0);
        canvas.drawRect(
          posterRect,
          Paint()
            ..shader = const LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              stops: [0.0, 0.45, 0.78, 1.0],
              colors: [
                Colors.transparent,
                Colors.transparent,
                Color(0xC8160E18),
                deepCanvas,
              ],
            ).createShader(posterRect),
        );
        final rx = size.width * 0.52;
        _paintPillBar(canvas, rx, size.height * 0.40, 52, 6, const Color(0x38FFFFFF));
        _paintPillBar(canvas, rx, size.height * 0.49, size.width * 0.38, 8, const Color(0xFFF8FAFC));
        _paintPillBar(canvas, rx, size.height * 0.58, size.width * 0.24, 4, const Color(0xCCD5DCE6));
        _paintPillBar(canvas, rx, size.height * 0.68, size.width * 0.40, 3, const Color(0x44FFFFFF));
        _paintPillBar(canvas, rx, size.height * 0.68, size.width * 0.19, 3, accent);
        canvas.drawCircle(Offset(rx + size.width * 0.20, size.height * 0.82), 9, Paint()..color = const Color(0xFFF8FAFC));

      case NowPlayingStyle.minimalFocus:
        final studioBg = tokens.isLight
            ? const Color(0xFFF5F3ED)
            : const Color(0xFF0A0B0D);
        canvas.drawRect(rect, Paint()..color = studioBg);
        final frameRect = Rect.fromCenter(
          center: Offset(size.width * 0.28, size.height * 0.52),
          width: size.height * 0.64,
          height: size.height * 0.64,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(frameRect, const Radius.circular(5)),
          Paint()..color = tokens.surfaceColor,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(frameRect, const Radius.circular(5)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0
            ..color = fg.withValues(alpha: 0.26),
        );
        _paintMiniAlbumArt(canvas, frameRect.deflate(5), 3);
        canvas.drawLine(
          Offset(size.width * 0.50, size.height * 0.18),
          Offset(size.width * 0.50, size.height * 0.86),
          Paint()
            ..color = fg.withValues(alpha: 0.16)
            ..strokeWidth = 1.0,
        );
        final rx = size.width * 0.56;
        _paintPillBar(canvas, rx, size.height * 0.28, 48, 3, muted.withValues(alpha: 0.55));
        canvas.drawLine(
          Offset(rx, size.height * 0.34),
          Offset(size.width * 0.90, size.height * 0.34),
          Paint()
            ..color = fg.withValues(alpha: 0.16)
            ..strokeWidth = 0.9,
        );
        _paintPillBar(canvas, rx, size.height * 0.40, size.width * 0.30, 7, fg);
        _paintPillBar(canvas, rx, size.height * 0.49, size.width * 0.20, 4, muted.withValues(alpha: 0.65));
        canvas.drawLine(
          Offset(rx, size.height * 0.62),
          Offset(size.width * 0.90, size.height * 0.62),
          Paint()
            ..color = fg.withValues(alpha: 0.24)
            ..strokeWidth = 1.2,
        );
        canvas.drawLine(
          Offset(rx, size.height * 0.62),
          Offset(rx + size.width * 0.16, size.height * 0.62),
          Paint()
            ..color = fg
            ..strokeWidth = 1.5,
        );
        canvas.drawCircle(Offset(rx + size.width * 0.16, size.height * 0.62), 2.5, Paint()..color = accent);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(rx + 28, size.height * 0.72, 24, 17),
            const Radius.circular(4),
          ),
          Paint()..color = fg,
        );

      case NowPlayingStyle.lyricsFirst:
        canvas.drawRect(rect, Paint()..color = tokens.backgroundColor);
        final sideCard = RRect.fromRectAndRadius(
          Rect.fromLTWH(16, 16, size.width * 0.24, size.height * 0.58),
          const Radius.circular(7),
        );
        canvas.drawRRect(sideCard, Paint()..color = tokens.surfaceColor.withValues(alpha: 0.85));
        _paintMiniAlbumArt(
          canvas,
          Rect.fromLTWH(24, 24, size.width * 0.24 - 16, size.width * 0.24 - 16),
          5,
        );
        _paintPillBar(canvas, 24, size.height * 0.58, size.width * 0.16, 4, fg);
        for (var i = 0; i < 5; i++) {
          _paintPillBar(
            canvas,
            size.width * 0.36,
            24 + i * 20.0,
            size.width * (i == 2 ? 0.50 : 0.40),
            i == 2 ? 6.5 : 4,
            i == 2 ? accent : muted.withValues(alpha: 0.38),
          );
        }
        final dock = RRect.fromRectAndRadius(
          Rect.fromLTWH(16, size.height * 0.80, size.width - 32, size.height * 0.13),
          const Radius.circular(6),
        );
        canvas.drawRRect(dock, Paint()..color = tokens.surfaceColor.withValues(alpha: 0.92));
        _paintPillBar(canvas, 44, size.height * 0.855, size.width - 78, 3, accent.withValues(alpha: 0.8));

      case NowPlayingStyle.ambientMesh:
        canvas.drawRect(
          rect,
          Paint()
            ..shader = const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color(0xFF2B1C3D),
                Color(0xFF561F2D),
                Color(0xFF171E36),
              ],
            ).createShader(rect),
        );
        canvas.drawRect(
          rect,
          Paint()
            ..shader = RadialGradient(
              center: const Alignment(-0.35, -0.25),
              radius: 0.72,
              colors: [
                const Color(0xFFF2A65A).withValues(alpha: 0.36),
                Colors.transparent,
              ],
            ).createShader(rect),
        );
        canvas.drawRect(rect, Paint()..color = const Color(0x6606080D));
        final artSize = size.height * 0.42;
        final artRect = Rect.fromCenter(
          center: Offset(size.width * 0.25, size.height * 0.36),
          width: artSize,
          height: artSize,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(artRect.inflate(4), const Radius.circular(10)),
          Paint()
            ..color = const Color(0x66E46B5C)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
        );
        _paintMiniAlbumArt(canvas, artRect, 6);
        final console = RRect.fromRectAndRadius(
          Rect.fromLTWH(18, size.height * 0.62, size.width * 0.42, size.height * 0.28),
          const Radius.circular(8),
        );
        canvas.drawRRect(console, Paint()..color = const Color(0xA60E121B));
        canvas.drawRRect(
          console,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0
            ..color = const Color(0x28FFFFFF),
        );
        _paintPillBar(canvas, 32, size.height * 0.69, size.width * 0.24, 4.5, const Color(0xFFF6F8FB));
        _paintPillBar(canvas, 32, size.height * 0.79, size.width * 0.32, 2.5, accent);
        final rightPane = RRect.fromRectAndRadius(
          Rect.fromLTWH(size.width * 0.52, 16, size.width * 0.42, size.height - 32),
          const Radius.circular(8),
        );
        canvas.drawRRect(rightPane, Paint()..color = const Color(0x880E121B));
        canvas.drawRRect(
          rightPane,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0
            ..color = const Color(0x28FFFFFF),
        );
        for (var i = 0; i < 4; i++) {
          _paintPillBar(
            canvas,
            size.width * 0.57,
            38 + i * 24.0,
            size.width * (i == 1 ? 0.30 : 0.22),
            i == 1 ? 5 : 3.5,
            i == 1 ? const Color(0xFFF6F8FB) : const Color(0x88D9E1EB),
          );
        }
    }
  }

  @override
  bool shouldRepaint(covariant _DesktopStageShowcasePainter oldDelegate) =>
      oldDelegate.style != style || oldDelegate.tokens != tokens;
}
