import 'package:lirvelo/ui/components/action_icons.dart';

import 'desktop_sleeve.dart';
import 'desktop_motion.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:lirvelo/core/online_consent.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/library/desktop_library.dart';
import 'package:lirvelo/library/library_controller.dart';
import 'package:lirvelo/library/library_filter_controller.dart';
import 'package:lirvelo/playback/replay_gain_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:lirvelo/theme/theme_controller.dart';
import 'package:lirvelo/ui/components/artwork_thumbnail.dart';
import 'package:lirvelo/ui/components/lirvelo_logo_mark.dart';
import 'package:lirvelo/ui/components/lirvelo_toast.dart';
import 'package:lirvelo/ui/components/motion_switcher.dart';
import 'package:lirvelo/ui/components/online_consent_dialog.dart';

const MethodChannel desktopNativeChannel = MethodChannel(
  'com.lirvelo.app/desktop',
);

/// Unified guard preventing playback/panel shortcuts while typing or dragging sliders.
bool isDesktopTextInputFocused(
  BuildContext context, {
  FocusNode? searchFocus,
  bool includeSlider = true,
}) {
  if (ModalRoute.of(context)?.isCurrent == false) return true;
  if (searchFocus?.hasFocus == true) return true;
  final focusCtx = FocusManager.instance.primaryFocus?.context;
  if (focusCtx == null) return false;
  if (focusCtx.widget is EditableText ||
      (includeSlider && focusCtx.widget is Slider)) {
    return true;
  }
  return focusCtx.findAncestorWidgetOfExactType<EditableText>() != null ||
      (includeSlider &&
          focusCtx.findAncestorWidgetOfExactType<Slider>() != null);
}

(bool, int, int)? _lastSyncedWindowTheme;

String formatDesktopDuration(int ms) {
  final totalSeconds = (ms ~/ 1000).clamp(0, 86400 * 7);
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

void syncDesktopWindowTheme(LirveloThemeTokens tokens, Brightness brightness) {
  if (defaultTargetPlatform != TargetPlatform.windows || !Platform.isWindows) {
    return;
  }
  final bg = tokens.surfaceColor;
  final fg = tokens.textColor;
  final isDark = brightness == Brightness.dark;
  final key = (isDark, bg.toARGB32(), fg.toARGB32());
  if (key == _lastSyncedWindowTheme) return;
  _lastSyncedWindowTheme = key;
  unawaited(
    desktopNativeChannel
        .invokeMethod<void>('setTheme', [
          isDark,
          (bg.r * 255).round().clamp(0, 255),
          (bg.g * 255).round().clamp(0, 255),
          (bg.b * 255).round().clamp(0, 255),
          (fg.r * 255).round().clamp(0, 255),
          (fg.g * 255).round().clamp(0, 255),
          (fg.b * 255).round().clamp(0, 255),
        ])
        .catchError((Object _) {}),
  );
}

/// Sleek macOS-style pill tab strip without garish M3 filled backgrounds.
class DesktopPillTabs<T> extends StatelessWidget {
  const DesktopPillTabs({
    super.key,
    required this.items,
    required this.selected,
    required this.onSelected,
    this.compact = false,
  });

  final List<(T value, String label)> items;
  final T selected;
  final ValueChanged<T> onSelected;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: tokens.backgroundColor.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(tokens.controlRadius),
        border: Border.all(color: tokens.borderColor.withValues(alpha: 0.7)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (value, label) in items)
            Flexible(
              child: InkWell(
                borderRadius: BorderRadius.circular(tokens.controlRadius),
                onTap: () => onSelected(value),
                child: AnimatedContainer(
                  duration: LirveloMotionSpec.of(context).tabSelection,
                  curve: LirveloMotionSpec.curveStandard,
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 10 : 14,
                    vertical: compact ? 5 : 7,
                  ),
                  decoration: BoxDecoration(
                    color: value == selected
                        ? tokens.elevatedSurfaceColor
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(
                      math.max(4, tokens.controlRadius - 2),
                    ),
                    border: value == selected
                        ? Border.all(
                            color: tokens.borderColor.withValues(alpha: 0.9),
                            width: 0.75,
                          )
                        : null,
                  ),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: tokens.bodyStyle(
                      color: value == selected
                          ? tokens.foregroundOn(tokens.elevatedSurfaceColor)
                          : tokens.subtextColor,
                      fontSize: compact ? 12 : 13,
                      fontWeight: value == selected
                          ? FontWeight.w600
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class DesktopBrand extends StatelessWidget {
  const DesktopBrand({super.key, this.compact = false, this.colors});

  final LirveloThemeTokens? colors;

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final tokens = colors ?? LirveloThemeTokens.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        LirveloLogoMark(
          size: 30,
          upperColor: tokens.isLight
              ? tokens.textColor
              : const Color(0xFFEAF4FA),
          lowerColor: tokens.accentColor,
          tight: true,
        ),
        if (!compact)
          Padding(
            padding: const EdgeInsets.only(left: 10),
            child: Text(
              'Lirvelo',
              style: tokens.displayStyle(
                color: tokens.textColor,
                fontSize: 21,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.6,
              ),
            ),
          ),
      ],
    );
  }
}

class DesktopArtwork extends StatelessWidget {
  const DesktopArtwork({
    super.key,
    required this.coverPath,
    required this.size,
    this.radius,
    this.seed,
    this.cacheRevision = 0,
  });

  final String? coverPath;
  final double size;
  final double? radius;
  final String? seed;
  final int cacheRevision;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    final effectiveRadius = radius ?? math.min(tokens.radiusSm, size * 0.16);
    if (coverPath != null && coverPath!.isNotEmpty) {
      return ArtworkThumbnail(
        coverPath: coverPath,
        cacheRevision: cacheRevision,
        size: size,
        radius: effectiveRadius,
        tokens: tokens,
      );
    }

    if (seed != null && seed!.trim().isNotEmpty) {
      return DesktopSleeve(name: seed!, size: size, radius: effectiveRadius);
    }
    final tint = tokens.elevatedSurfaceColor;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(effectiveRadius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [tint, tokens.surfaceColor],
        ),
        border: Border.all(
          color: tokens.borderColor.withValues(alpha: 0.7),
          width: 0.75,
        ),
      ),
      child: Center(
        child: LirveloLogoMark(
          size: size * 0.44,
          upperColor: tokens.textColor.withValues(alpha: 0.65),
          lowerColor: tokens.accentColor.withValues(alpha: 0.85),
          tight: true,
        ),
      ),
    );
  }
}

class DesktopVinylEmblem extends StatelessWidget {
  const DesktopVinylEmblem({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return AspectRatio(
      aspectRatio: 1,
      child: LayoutBuilder(
        builder: (context, constraints) => CustomPaint(
          painter: _VinylPainter(tokens: tokens),
          child: Center(
            child: LirveloLogoMark(
              size: constraints.maxWidth * 0.17,
              upperColor: tokens.isLight
                  ? tokens.textColor
                  : const Color(0xFFEAF4FA),
              lowerColor: tokens.accentColor,
              tight: true,
            ),
          ),
        ),
      ),
    );
  }
}

class _VinylPainter extends CustomPainter {
  const _VinylPainter({required this.tokens});

  final LirveloThemeTokens tokens;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final rect = Rect.fromCircle(center: center, radius: r);
    final base = tokens.isLight ? const Color(0xff25282b) : tokens.surfaceColor;
    final sheen = Color.lerp(base, tokens.accentColor, 0.24)!;
    final deep = tokens.isLight
        ? const Color(0xff101216)
        : Color.lerp(tokens.backgroundColor, base, 0.45)!;

    final paint = Paint()
      ..shader = SweepGradient(
        transform: const GradientRotation(-0.46),
        colors: [base, sheen, deep, base, sheen, deep, base],
        stops: const [0.0, 0.16, 0.28, 0.50, 0.68, 0.84, 1.0],
      ).createShader(rect);
    canvas.drawCircle(center, r, paint);

    paint
      ..shader = null
      ..style = PaintingStyle.stroke;

    for (var i = 0; i < 110; i++) {
      final groove = r * (0.34 + i * 0.0058);
      paint
        ..strokeWidth = math.max(0.45, r * 0.002)
        ..color = i % 24 == 0
            ? tokens.accentColor.withValues(alpha: 0.24)
            : tokens.borderColor.withValues(alpha: i.isEven ? 0.35 : 0.14);
      canvas.drawCircle(center, groove, paint);
    }

    paint
      ..color = tokens.elevatedSurfaceColor
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, r * 0.31, paint);

    paint
      ..color = tokens.borderColor
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(center, r * 0.31, paint);
    canvas.drawCircle(center, r * 0.992, paint);
  }

  @override
  bool shouldRepaint(_VinylPainter oldDelegate) => oldDelegate.tokens != tokens;
}

class DesktopWelcome extends ConsumerStatefulWidget {
  const DesktopWelcome({super.key});

  @override
  ConsumerState<DesktopWelcome> createState() => _DesktopWelcomeState();
}

class _DesktopWelcomeState extends ConsumerState<DesktopWelcome> {
  int _step = 0;

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.windows && Platform.isWindows) {
      desktopNativeChannel.setMethodCallHandler((call) async {
        if (!mounted || call.method != 'folders') return;
        final paths = (call.arguments as List).cast<String>();
        var addedAny = false;
        for (final path in paths) {
          if (!await Directory(path).exists()) continue;
          try {
            await ref.read(desktopRootsProvider.notifier).add(path);
            addedAny = true;
          } on PlatformException catch (e) {
            if (mounted) {
              LirveloToast.show(
                ToastMessage(content: Text(e.message ?? e.code)),
              );
            }
          }
        }
        if (addedAny && mounted) {
          final strings = ref.read(stringsProvider);
          LirveloToast.show(
            ToastMessage(content: Text(strings.desktopFolderAddedToast)),
          );
          await ref.read(libraryProvider.notifier).scan();
        }
      });
    }
  }

  @override
  void dispose() {
    if (defaultTargetPlatform == TargetPlatform.windows && Platform.isWindows) {
      desktopNativeChannel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);
    final motion = LirveloMotionSpec.of(context);
    final brightness = Theme.of(context).brightness;
    syncDesktopWindowTheme(tokens, brightness);

    final lib = ref.watch(libraryProvider);
    final busy = lib.isLoading || lib.value?.scanning == true;
    final roots = ref.watch(desktopRootsProvider).value ?? const <String>[];
    final settings = ref.read(appSettingsProvider.notifier);
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 920;

    final stepTitles = [
      strings.desktopSetupStep1Title,
      strings.desktopSetupStep2Title,
      strings.desktopSetupStep3Title,
      strings.desktopSetupStep4Title,
    ];

    return Scaffold(
      backgroundColor: tokens.backgroundColor,
      body: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.75, -0.10),
                  radius: 0.90,
                  colors: [
                    tokens.accentColor.withValues(
                      alpha: tokens.isLight ? 0.12 : 0.14,
                    ),
                    tokens.backgroundColor,
                  ],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 24 : 48,
                vertical: 20,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const DesktopBrand(),
                      const SizedBox(width: 24),
                      if (!compact)
                        Row(
                          children: [
                            for (var i = 0; i < 4; i++)
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(
                                    tokens.radiusPill,
                                  ),
                                  onTap: () => setState(() => _step = i),
                                  child: AnimatedContainer(
                                    duration: motion.fastFade,
                                    width: i == _step ? 28 : 10,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: i <= _step
                                          ? tokens.accentColor
                                          : tokens.borderColor,
                                      borderRadius: BorderRadius.circular(
                                        tokens.radiusPill,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      const Spacer(),
                      DesktopPillTabs<AppLanguage>(
                        compact: true,
                        items: const [
                          (AppLanguage.en, 'EN'),
                          (AppLanguage.tr, 'TR'),
                        ],
                        selected: ref.watch(appLanguageProvider),
                        onSelected: (lang) => ref
                            .read(appLanguageProvider.notifier)
                            .setLanguage(lang),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: Row(
                      children: [
                        Expanded(
                          flex: 7,
                          child: Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 560),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    stepTitles[_step],
                                    style: tokens.displayStyle(
                                      color: tokens.textColor,
                                      fontSize: compact ? 28 : 36,
                                      height: 1.1,
                                      letterSpacing: -1.0,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Expanded(
                                    child: MotionSwitcher(
                                      duration: motion.controlFade,
                                      child: DesktopEntrance(
                                        key: ValueKey(_step),
                                        child: switch (_step) {
                                          0 => _buildStep1Appearance(
                                            tokens,
                                            strings,
                                          ),
                                          1 => _buildStep2Library(
                                            tokens,
                                            strings,
                                            roots,
                                            busy,
                                          ),
                                          2 => _buildStep3AudioLyrics(
                                            tokens,
                                            strings,
                                          ),
                                          _ => _buildStep4Summary(
                                            tokens,
                                            strings,
                                            roots,
                                          ),
                                        },
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Wrap(
                                    spacing: 12,
                                    runSpacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      if (_step > 0)
                                        OutlinedButton(
                                          onPressed: () =>
                                              setState(() => _step--),
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: tokens.textColor,
                                            side: BorderSide(
                                              color: tokens.borderColor,
                                            ),
                                          ),
                                          child: Text(strings.desktopPrevStep),
                                        ),
                                      FilledButton.icon(
                                        style: FilledButton.styleFrom(
                                          backgroundColor: tokens.accentColor,
                                          foregroundColor: tokens.onAccentColor,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 20,
                                            vertical: 14,
                                          ),
                                          shape: RoundedRectangleBorder(
                                            borderRadius: BorderRadius.circular(
                                              tokens.controlRadius,
                                            ),
                                          ),
                                        ),
                                        onPressed: busy
                                            ? null
                                            : () async {
                                                if (_step < 3) {
                                                  setState(() => _step++);
                                                } else {
                                                  await settings
                                                      .completeOnboarding();
                                                }
                                              },
                                        icon: Icon(
                                          _step == 3
                                              ? ActionIcons.play
                                              : Icons.arrow_forward_rounded,
                                          size: 19,
                                        ),
                                        label: Text(
                                          busy
                                              ? strings.desktopScanningLabel
                                              : _step == 3
                                              ? strings.desktopStartListening
                                              : strings.desktopNextStep,
                                        ),
                                      ),
                                      TextButton(
                                        style: TextButton.styleFrom(
                                          foregroundColor: tokens.subtextColor,
                                        ),
                                        onPressed: settings.completeOnboarding,
                                        child: Text(strings.desktopSkipSetup),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (!compact) ...[
                          const SizedBox(width: 36),
                          Expanded(
                            flex: 5,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 380,
                                  maxHeight: 380,
                                ),
                                child: _SetupRecord(step: _step),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStep1Appearance(LirveloThemeTokens tokens, AppStrings strings) {
    final themeCtrl = ref.read(themeControllerProvider.notifier);
    final appSettings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DesktopPillTabs<ThemeMode>(
            items: [
              (ThemeMode.dark, strings.themeModeLabel('dark')),
              (ThemeMode.light, strings.themeModeLabel('light')),
              (ThemeMode.system, strings.themeModeLabel('system')),
            ],
            selected: tokens.themeMode,
            onSelected: themeCtrl.setThemeMode,
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final palette in LirveloThemePalette.all)
                _PaletteSwatchChip(
                  palette: palette,
                  selected: palette.id == tokens.packId,
                  onTap: () => themeCtrl.selectPack(palette.id),
                ),
            ],
          ),
          const SizedBox(height: 16),
          _SetupCard(
            children: [
              SwitchListTile(
                dense: true,
                title: Text(strings.pureBlackTitle),
                subtitle: Text(strings.pureBlackSubtitle),
                value: tokens.isPureBlack,
                activeThumbColor: tokens.accentColor,
                onChanged: themeCtrl.setPureBlack,
              ),
              Divider(height: 1, color: tokens.borderColor),
              SwitchListTile(
                dense: true,
                title: Text(strings.onboardingDynamicCoverTheme),
                subtitle: Text(strings.dynamicCoverThemeSubtitle),
                value: tokens.dynamicCoverTheme,
                activeThumbColor: tokens.accentColor,
                onChanged: themeCtrl.setDynamicCoverTheme,
              ),
              Divider(height: 1, color: tokens.borderColor),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        strings.cornerStyleTitle,
                        style: tokens.bodyStyle(
                          color: tokens.textColor,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    DesktopPillTabs<CoverCornerStyle>(
                      compact: true,
                      items: [
                        (CoverCornerStyle.sharp, strings.cornerStyleSharp),
                        (CoverCornerStyle.soft, strings.cornerStyleSoft),
                        (CoverCornerStyle.rounded, strings.cornerStyleRounded),
                      ],
                      selected: appSettings.coverCornerStyle,
                      onSelected: (style) {
                        settingsCtrl.setCoverCornerStyle(style);
                        final mapped = switch (style) {
                          CoverCornerStyle.sharp => LirveloCornerStyle.sharp,
                          CoverCornerStyle.soft => LirveloCornerStyle.soft,
                          CoverCornerStyle.rounded =>
                            LirveloCornerStyle.rounded,
                        };
                        themeCtrl.setCornerStyle(mapped);
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStep2Library(
    LirveloThemeTokens tokens,
    AppStrings strings,
    List<String> roots,
    bool busy,
  ) {
    final filterState = ref.watch(libraryFilterProvider);
    final filterCtrl = ref.read(libraryFilterProvider.notifier);

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SetupCard(
            children: [
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      alignment: WrapAlignment.spaceBetween,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              ActionIcons.folders,
                              size: 18,
                              color: tokens.accentColor,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              strings.desktopAddedFolders,
                              style: tokens.bodyStyle(
                                color: tokens.textColor,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: tokens.accentColor,
                            foregroundColor: tokens.onAccentColor,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                          ),
                          onPressed: busy
                              ? null
                              : () async {
                                  await ref
                                      .read(libraryProvider.notifier)
                                      .requestPermission();
                                  await ref
                                      .read(desktopRootsProvider.notifier)
                                      .refresh();
                                },
                          icon: const Icon(
                            Icons.create_new_folder_outlined,
                            size: 17,
                          ),
                          label: Text(strings.desktopAddFolder),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (roots.isEmpty)
                      Text(
                        strings.desktopDropFoldersHint,
                        style: tokens.bodyStyle(
                          color: tokens.subtextColor,
                          fontSize: 12.5,
                        ),
                      )
                    else
                      for (final root in roots)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Row(
                            children: [
                              Icon(
                                ActionIcons.folderActive,
                                size: 16,
                                color: tokens.accentColor,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  root,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: tokens.bodyStyle(
                                    color: tokens.textColor,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: strings.desktopRemoveFolder,
                                visualDensity: VisualDensity.compact,
                                icon: Icon(
                                  Icons.close_rounded,
                                  size: 16,
                                  color: tokens.subtextColor,
                                ),
                                onPressed: busy
                                    ? null
                                    : () => ref
                                          .read(desktopRootsProvider.notifier)
                                          .remove(root),
                              ),
                            ],
                          ),
                        ),
                  ],
                ),
              ),
              Divider(height: 1, color: tokens.borderColor),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        strings.onboardingShortAudioTitle,
                        style: tokens.bodyStyle(
                          color: tokens.textColor,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    DesktopPillTabs<int>(
                      compact: true,
                      items: [
                        (0, strings.replayGainOff),
                        (15, '15s'),
                        (30, '30s'),
                        (60, '60s'),
                      ],
                      selected: filterState.minTrackDurationSec,
                      onSelected: filterCtrl.setMinDurationSec,
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: tokens.borderColor),
              SwitchListTile(
                dense: true,
                title: Text(strings.desktopHideDuplicatesTitle),
                value: filterState.hideDuplicates,
                activeThumbColor: tokens.accentColor,
                onChanged: filterCtrl.setHideDuplicates,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStep3AudioLyrics(LirveloThemeTokens tokens, AppStrings strings) {
    final rgState = ref.watch(replayGainControllerProvider);
    final rgCtrl = ref.read(replayGainControllerProvider.notifier);
    final appSettings = ref.watch(appSettingsProvider);
    final settingsCtrl = ref.read(appSettingsProvider.notifier);
    final themeCtrl = ref.read(themeControllerProvider.notifier);

    return SingleChildScrollView(
      child: _SetupCard(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    strings.replayGainTitle,
                    style: tokens.bodyStyle(
                      color: tokens.textColor,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                DesktopPillTabs<ReplayGainMode>(
                  compact: true,
                  items: [
                    (ReplayGainMode.off, strings.replayGainOff),
                    (ReplayGainMode.track, strings.replayGainTrack),
                    (ReplayGainMode.album, strings.replayGainAlbum),
                  ],
                  selected: rgState.mode,
                  onSelected: rgCtrl.setMode,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: tokens.borderColor),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    strings.seekbarTitle,
                    style: tokens.bodyStyle(
                      color: tokens.textColor,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                DesktopPillTabs<ProgressBarStyle>(
                  compact: true,
                  items: [
                    (ProgressBarStyle.thinLine, strings.seekbarThinLine),
                    (ProgressBarStyle.waveform, strings.seekbarWaveform),
                    (ProgressBarStyle.segmented, strings.seekbarSegmented),
                    (ProgressBarStyle.analogRuler, strings.desktopProgressRuler),
                  ],
                  selected: tokens.progressBarStyle,
                  onSelected: themeCtrl.setProgressBarStyle,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: tokens.borderColor),
          SwitchListTile(
            dense: true,
            title: Text(strings.autoFetchLyricsTitle),
            subtitle: Text(strings.autoFetchLyricsSubtitle),
            value: appSettings.autoFetchLyrics,
            activeThumbColor: tokens.accentColor,
            onChanged: (enabled) async {
              if (enabled && !onlineConsent.value) {
                final granted = await requestOnlineConsent(context, strings);
                if (!granted) return;
              }
              await settingsCtrl.setAutoFetchLyrics(enabled);
            },
          ),
          Divider(height: 1, color: tokens.borderColor),
          SwitchListTile(
            dense: true,
            title: Text(strings.romajiTranslitTitle),
            subtitle: Text(strings.romajiTranslitSubtitle),
            value: appSettings.japaneseTransliteration,
            activeThumbColor: tokens.accentColor,
            onChanged: settingsCtrl.setJapaneseTransliteration,
          ),
          Divider(height: 1, color: tokens.borderColor),
          SwitchListTile(
            dense: true,
            title: Text(strings.desktopMinimizeToTrayTitle),
            subtitle: Text(strings.desktopMinimizeToTraySubtitle),
            value: appSettings.minimizeToTrayOnClose,
            activeThumbColor: tokens.accentColor,
            onChanged: settingsCtrl.setMinimizeToTrayOnClose,
          ),
        ],
      ),
    );
  }

  Widget _buildStep4Summary(
    LirveloThemeTokens tokens,
    AppStrings strings,
    List<String> roots,
  ) {
    final palette = LirveloThemePalette.findById(tokens.packId);
    final rg = ref.watch(replayGainControllerProvider);
    final appSettings = ref.watch(appSettingsProvider);

    return SingleChildScrollView(
      child: _SetupCard(
        children: [
          ListTile(
            leading: Icon(Icons.palette_outlined, color: tokens.accentColor),
            title: Text(strings.settingsCategoryAppearance),
            subtitle: Text(
              '${palette.wadaNumber} · ${tokens.isLight ? strings.themeModeLabel('light') : strings.themeModeLabel('dark')}',
            ),
          ),
          Divider(height: 1, color: tokens.borderColor),
          ListTile(
            leading: Icon(
              ActionIcons.folderInactive,
              color: tokens.accentColor,
            ),
            title: Text(strings.desktopAddedFolders),
            subtitle: Text(
              roots.isEmpty
                  ? strings.desktopNoFoldersAdded
                  : roots.map(p.basename).join(', '),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Divider(height: 1, color: tokens.borderColor),
          ListTile(
            leading: Icon(Icons.headphones_outlined, color: tokens.accentColor),
            title: Text(strings.replayGainTitle),
            subtitle: Text(
              '${rg.mode.name.toUpperCase()} · ${strings.autoFetchLyricsTitle}: ${appSettings.autoFetchLyrics ? "ON" : "OFF"}',
            ),
          ),
        ],
      ),
    );
  }
}

class _SetupCard extends StatelessWidget {
  const _SetupCard({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return Material(
      color: tokens.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(tokens.cardRadius),
        side: BorderSide(color: tokens.borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

class _PaletteSwatchChip extends StatelessWidget {
  const _PaletteSwatchChip({
    required this.palette,
    required this.selected,
    required this.onTap,
  });

  final LirveloThemePalette palette;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(tokens.radiusPill),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? tokens.elevatedSurfaceColor : tokens.surfaceColor,
          borderRadius: BorderRadius.circular(tokens.radiusPill),
          border: Border.all(
            color: selected ? tokens.accentColor : tokens.borderColor,
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final c in palette.paletteSwatches.take(3))
              Container(
                width: 10,
                height: 10,
                margin: const EdgeInsets.only(right: 3),
                decoration: BoxDecoration(color: c, shape: BoxShape.circle),
              ),
            const SizedBox(width: 4),
            Text(
              palette.wadaNumber,
              style: tokens.bodyStyle(
                color: selected ? tokens.textColor : tokens.subtextColor,
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                fontFeatures: kTabularFigures,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DesktopLibraryJumpState {
  const DesktopLibraryJumpState({
    this.section = 0,
    this.groupName,
    this.nonce = 0,
  });

  final int section;
  final String? groupName;
  final int nonce;
}

class DesktopLibraryJumpNotifier extends Notifier<DesktopLibraryJumpState> {
  @override
  DesktopLibraryJumpState build() => const DesktopLibraryJumpState();

  void jumpToAlbum(String album) {
    final trimmed = album.trim();
    if (trimmed.isEmpty) return;
    state = DesktopLibraryJumpState(
      section: 1,
      groupName: trimmed,
      nonce: state.nonce + 1,
    );
  }

  void jumpToArtist(String artist) {
    final trimmed = artist.trim();
    if (trimmed.isEmpty) return;
    state = DesktopLibraryJumpState(
      section: 2,
      groupName: trimmed,
      nonce: state.nonce + 1,
    );
  }
}

final desktopLibraryJumpProvider =
    NotifierProvider<DesktopLibraryJumpNotifier, DesktopLibraryJumpState>(
      DesktopLibraryJumpNotifier.new,
    );

class DesktopMetaLink extends StatefulWidget {
  const DesktopMetaLink({
    super.key,
    required this.text,
    required this.style,
    this.onTap,
    this.maxLines = 1,
    this.textAlign,
  });

  final String text;
  final TextStyle style;
  final VoidCallback? onTap;
  final int maxLines;
  final TextAlign? textAlign;

  @override
  State<DesktopMetaLink> createState() => _DesktopMetaLinkState();
}

class _DesktopMetaLinkState extends State<DesktopMetaLink> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    if (widget.onTap == null) {
      return Text(
        widget.text,
        maxLines: widget.maxLines,
        overflow: TextOverflow.ellipsis,
        textAlign: widget.textAlign,
        style: widget.style,
      );
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Text(
          widget.text,
          maxLines: widget.maxLines,
          overflow: TextOverflow.ellipsis,
          textAlign: widget.textAlign,
          style: widget.style.copyWith(
            decoration: _hovered
                ? TextDecoration.underline
                : TextDecoration.none,
            decorationColor: widget.style.color,
          ),
        ),
      ),
    );
  }
}

/// The record slides out of its sleeve as setup progresses.
class _SetupRecord extends StatelessWidget {
  const _SetupRecord({required this.step});
  final int step;

  @override
  Widget build(BuildContext context) {
    final motion = LirveloMotionSpec.of(context);
    final tokens = LirveloThemeTokens.of(context);
    return AspectRatio(
      aspectRatio: 1,
      child: LayoutBuilder(
        builder: (context, box) {
          final side = box.maxWidth * .69;
          return Stack(
            alignment: Alignment.centerLeft,
            children: [
              AnimatedPositioned(
                duration: motion.spatialMotionEnabled
                    ? motion.durationContainer
                    : Duration.zero,
                curve: LirveloMotionSpec.curveEnter,
                left: box.maxWidth * (.14 + step * .055),
                child: AnimatedRotation(
                  turns: step * .16,
                  curve: LirveloMotionSpec.curveStandard,
                  duration: motion.spatialMotionEnabled
                      ? motion.durationAmbient
                      : Duration.zero,
                  child: SizedBox.square(
                    dimension: side,
                    child: const DesktopVinylEmblem(),
                  ),
                ),
              ),
              Transform.rotate(
                angle: -.065,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: .22),
                        blurRadius: 20,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: Stack(
                    children: [
                      MotionSwitcher(
                        duration: motion.controlFade,
                        child: DesktopSleeve(
                          key: ValueKey(step),
                          name: const [
                            'Quiet Places',
                            'Bahar',
                            'Eylül',
                            'Ufuk',
                          ][step],
                          size: side,
                          radius: tokens.radiusSm,
                        ),
                      ),
                      Positioned(
                        top: side * .055,
                        left: side * .055,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: tokens.backgroundColor,
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Padding(
                            padding: EdgeInsets.all(side * .035),
                            child: LirveloLogoMark(
                              size: side * .09,
                              upperColor: tokens.textColor,
                              lowerColor: tokens.accentColor,
                              tight: true,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
