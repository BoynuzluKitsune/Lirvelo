import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/theme/dynamic_cover_theme_service.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

final themeControllerProvider =
    NotifierProvider<ThemeController, LirveloThemeTokens>(ThemeController.new);

class ThemeController extends Notifier<LirveloThemeTokens> {
  static const _kPackIdKey = 'theme_pack_id';
  static const _kThemeModeKey = 'theme_appearance_mode';
  static const _kCornerRadiusKey = 'theme_corner_radius';
  static const _kFormatBadgesKey = 'theme_format_badges';
  static const _kTrackDurationKey = 'theme_track_duration';
  static const _kCompactListKey = 'theme_compact_list';
  static const _kDynamicGlowKey = 'theme_dynamic_glow';
  int get _defaultTab =>
      defaultTargetPlatform == TargetPlatform.windows ? 0 : 1;
  static const _kStartupTabKey = 'theme_startup_tab';
  static const _kProgressStyleKey = 'theme_progress_style';
  static const _kAlphabetScrollerKey = 'theme_alphabet_scroller';
  static const _kReduceMotionKey = 'theme_reduce_motion';
  static const _kDynamicCoverKey = 'theme_dynamic_cover';
  static const _kAnimationSpeedKey = 'theme_animation_speed';
  static const _kPureBlackKey = 'theme_pure_black';
  static const _kLiquidGlassKey = 'theme_liquid_glass';

  SharedPreferences? _prefs;
  bool _hasCustomCornerRadius = false;
  int? _activeDynamicSeedArgb;

  @override
  LirveloThemeTokens build() {
    _initPrefs();
    final brightness = _effectiveBrightnessFor(ThemeMode.system);
    return LirveloThemePalette.wada255
        .forBrightness(brightness)
        .copyWith(themeMode: ThemeMode.system, startupTab: _defaultTab);
  }

  Future<SharedPreferences> _ensurePrefs() async {
    return _prefs ??= await SharedPreferences.getInstance();
  }

  ThemeMode _decodeThemeMode(String? raw) {
    return switch (raw) {
      'system' => ThemeMode.system,
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  String _encodeThemeMode(ThemeMode mode) {
    return switch (mode) {
      ThemeMode.system => 'system',
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
    };
  }

  Brightness _effectiveBrightnessFor(ThemeMode mode) {
    return switch (mode) {
      ThemeMode.light => Brightness.light,
      ThemeMode.dark => Brightness.dark,
      ThemeMode.system =>
        WidgetsBinding.instance.platformDispatcher.platformBrightness,
    };
  }

  LirveloThemeTokens _buildResolvedState({
    required String packId,
    required ThemeMode themeMode,
    double? cornerRadius,
    required bool showFormatBadges,
    required bool showTrackDuration,
    required bool compactListMode,
    required bool useDynamicCoverGlow,
    required int startupTab,
    required ProgressBarStyle progressBarStyle,
    required bool showAlphabetScroller,
    required bool reduceMotion,
    required bool dynamicCoverTheme,
    AnimationSpeed? animationSpeed,
    bool? isPureBlack,
    bool? useLiquidGlass,
  }) {
    final palette = LirveloThemePalette.findById(packId);
    final brightness = _effectiveBrightnessFor(themeMode);
    final base = palette
        .forBrightness(brightness)
        .copyWith(
          themeMode: themeMode,
          cornerRadius: cornerRadius,
          showFormatBadges: showFormatBadges,
          showTrackDuration: showTrackDuration,
          compactListMode: compactListMode,
          useDynamicCoverGlow: useDynamicCoverGlow,
          startupTab: startupTab,
          progressBarStyle: progressBarStyle,
          showAlphabetScroller: showAlphabetScroller,
          reduceMotion: reduceMotion,
          animationSpeed: animationSpeed ?? state.animationSpeed,
          dynamicCoverTheme: dynamicCoverTheme,
          isPureBlack: isPureBlack ?? state.isPureBlack,
          useLiquidGlass: useLiquidGlass ?? state.useLiquidGlass,
          clearDynamicSeed: true,
        );
    final withSeed = (dynamicCoverTheme && _activeDynamicSeedArgb != null)
        ? applyDynamicSeedToTokens(
            base: base,
            seedArgb: _activeDynamicSeedArgb!,
          )
        : base;
    return withSeed.applyPureBlackIfNeeded();
  }

  Future<void> _initPrefs() async {
    final prefs = await _ensurePrefs();
    final savedPackId = prefs.getString(_kPackIdKey);
    final palette = LirveloThemePalette.findById(savedPackId);

    // Migrate removed legacy theme IDs cleanly to 'wada_255'.
    if (savedPackId != null && savedPackId != palette.id) {
      await prefs.setString(_kPackIdKey, palette.id);
    }

    final mode = _decodeThemeMode(prefs.getString(_kThemeModeKey));

    final customRadius = prefs.getDouble(_kCornerRadiusKey);
    _hasCustomCornerRadius = customRadius != null;
    final customBadges = prefs.getBool(_kFormatBadgesKey) ?? false;
    final customDuration = prefs.getBool(_kTrackDurationKey) ?? true;
    final customCompact = prefs.getBool(_kCompactListKey) ?? false;
    final customGlow = prefs.getBool(_kDynamicGlowKey) ?? true;
    final customStartupTab = prefs.getInt(_kStartupTabKey) ?? _defaultTab;
    final customProgressStyle = ProgressBarStyle.decode(
      prefs.get(_kProgressStyleKey),
    );
    final customScroller = prefs.getBool(_kAlphabetScrollerKey) ?? true;
    final customReduceMotion = prefs.getBool(_kReduceMotionKey) ?? false;
    final speedIdx = prefs.getInt(_kAnimationSpeedKey);
    var customSpeed = speedIdx == null
        ? AnimationSpeed.normal
        : AnimationSpeed.values[speedIdx.clamp(
            0,
            AnimationSpeed.values.length - 1,
          )];
    if (customReduceMotion) customSpeed = AnimationSpeed.off;
    final customDynamicCover = prefs.getBool(_kDynamicCoverKey) ?? false;
    final customPureBlack = prefs.getBool(_kPureBlackKey) ?? false;
    final rawGlass = prefs.get(_kLiquidGlassKey);
    final customLiquidGlass = rawGlass is bool ? rawGlass : false;

    state = _buildResolvedState(
      packId: palette.id,
      themeMode: mode,
      cornerRadius: customRadius,
      showFormatBadges: customBadges,
      showTrackDuration: customDuration,
      compactListMode: customCompact,
      useDynamicCoverGlow: customGlow,
      startupTab: customStartupTab,
      progressBarStyle: customProgressStyle,
      showAlphabetScroller: customScroller,
      reduceMotion: customReduceMotion || customSpeed == AnimationSpeed.off,
      animationSpeed: customSpeed,
      dynamicCoverTheme: customDynamicCover,
      isPureBlack: customPureBlack,
      useLiquidGlass: customLiquidGlass,
    );
  }

  Future<void> selectPack(String packId) async {
    final palette = LirveloThemePalette.findById(packId);
    state = _buildResolvedState(
      packId: palette.id,
      themeMode: state.themeMode,
      cornerRadius: _hasCustomCornerRadius ? state.cornerRadius : null,
      showFormatBadges: state.showFormatBadges,
      showTrackDuration: state.showTrackDuration,
      compactListMode: state.compactListMode,
      useDynamicCoverGlow: state.useDynamicCoverGlow,
      startupTab: state.startupTab,
      progressBarStyle: state.progressBarStyle,
      showAlphabetScroller: state.showAlphabetScroller,
      reduceMotion: state.reduceMotion,
      dynamicCoverTheme: state.dynamicCoverTheme,
    );

    final prefs = await _ensurePrefs();
    await prefs.setString(_kPackIdKey, palette.id);
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (state.themeMode == mode) return;
    state = _buildResolvedState(
      packId: state.packId,
      themeMode: mode,
      cornerRadius: _hasCustomCornerRadius ? state.cornerRadius : null,
      showFormatBadges: state.showFormatBadges,
      showTrackDuration: state.showTrackDuration,
      compactListMode: state.compactListMode,
      useDynamicCoverGlow: state.useDynamicCoverGlow,
      startupTab: state.startupTab,
      progressBarStyle: state.progressBarStyle,
      showAlphabetScroller: state.showAlphabetScroller,
      reduceMotion: state.reduceMotion,
      dynamicCoverTheme: state.dynamicCoverTheme,
    );

    final prefs = await _ensurePrefs();
    await prefs.setString(_kThemeModeKey, _encodeThemeMode(mode));
  }

  Future<void> setCornerRadius(double radius) async {
    _hasCustomCornerRadius = true;
    state = state.copyWith(cornerRadius: radius);
    final prefs = await _ensurePrefs();
    await prefs.setDouble(_kCornerRadiusKey, radius);
  }

  Future<void> setCornerStyle(LirveloCornerStyle style) async {
    final radius = switch (style) {
      LirveloCornerStyle.sharp => 4.0,
      LirveloCornerStyle.soft => 12.0,
      LirveloCornerStyle.rounded => 20.0,
    };
    await setCornerRadius(radius);
  }

  Future<void> setShowFormatBadges(bool show) async {
    state = state.copyWith(showFormatBadges: show);
    final prefs = await _ensurePrefs();
    await prefs.setBool(_kFormatBadgesKey, show);
  }

  Future<void> setShowTrackDuration(bool show) async {
    state = state.copyWith(showTrackDuration: show);
    final prefs = await _ensurePrefs();
    await prefs.setBool(_kTrackDurationKey, show);
  }

  Future<void> setCompactListMode(bool compact) async {
    state = state.copyWith(compactListMode: compact);
    final prefs = await _ensurePrefs();
    await prefs.setBool(_kCompactListKey, compact);
  }

  Future<void> setUseDynamicCoverGlow(bool glow) async {
    state = state.copyWith(useDynamicCoverGlow: glow);
    final prefs = await _ensurePrefs();
    await prefs.setBool(_kDynamicGlowKey, glow);
  }

  Future<void> setStartupTab(int tab) async {
    state = state.copyWith(startupTab: tab);
    final prefs = await _ensurePrefs();
    await prefs.setInt(_kStartupTabKey, tab);
  }

  Future<void> setProgressBarStyle(ProgressBarStyle style) async {
    state = state.copyWith(progressBarStyle: style);
    final prefs = await _ensurePrefs();
    await prefs.setInt(_kProgressStyleKey, style.index);
  }

  Future<void> setShowAlphabetScroller(bool show) async {
    state = state.copyWith(showAlphabetScroller: show);
    final prefs = await _ensurePrefs();
    await prefs.setBool(_kAlphabetScrollerKey, show);
  }

  Future<void> setReduceMotion(bool enabled) async {
    final speed = enabled
        ? AnimationSpeed.off
        : (state.animationSpeed == AnimationSpeed.off
              ? AnimationSpeed.normal
              : state.animationSpeed);
    state = state.copyWith(reduceMotion: enabled, animationSpeed: speed);
    final prefs = await _ensurePrefs();
    await prefs.setBool(_kReduceMotionKey, enabled);
    await prefs.setInt(_kAnimationSpeedKey, speed.index);
  }

  Future<void> setAnimationSpeed(AnimationSpeed speed) async {
    state = state.copyWith(
      animationSpeed: speed,
      reduceMotion: speed == AnimationSpeed.off,
    );
    final prefs = await _ensurePrefs();
    await prefs.setInt(_kAnimationSpeedKey, speed.index);
    await prefs.setBool(_kReduceMotionKey, speed == AnimationSpeed.off);
  }

  Future<void> setPureBlack(bool enabled) async {
    state = _buildResolvedState(
      packId: state.packId,
      themeMode: state.themeMode,
      cornerRadius: _hasCustomCornerRadius ? state.cornerRadius : null,
      showFormatBadges: state.showFormatBadges,
      showTrackDuration: state.showTrackDuration,
      compactListMode: state.compactListMode,
      useDynamicCoverGlow: state.useDynamicCoverGlow,
      startupTab: state.startupTab,
      progressBarStyle: state.progressBarStyle,
      showAlphabetScroller: state.showAlphabetScroller,
      reduceMotion: state.reduceMotion,
      dynamicCoverTheme: state.dynamicCoverTheme,
      isPureBlack: enabled,
    );
    final prefs = await _ensurePrefs();
    await prefs.setBool(_kPureBlackKey, enabled);
  }

  Future<void> setUseLiquidGlass(bool enabled) async {
    state = state.copyWith(useLiquidGlass: enabled);
    final prefs = await _ensurePrefs();
    await prefs.setBool(_kLiquidGlassKey, enabled);
  }

  Future<void> setDynamicCoverTheme(bool enabled) async {
    if (!enabled) _activeDynamicSeedArgb = null;
    state = _buildResolvedState(
      packId: state.packId,
      themeMode: state.themeMode,
      cornerRadius: _hasCustomCornerRadius ? state.cornerRadius : null,
      showFormatBadges: state.showFormatBadges,
      showTrackDuration: state.showTrackDuration,
      compactListMode: state.compactListMode,
      useDynamicCoverGlow: state.useDynamicCoverGlow,
      startupTab: state.startupTab,
      progressBarStyle: state.progressBarStyle,
      showAlphabetScroller: state.showAlphabetScroller,
      reduceMotion: state.reduceMotion,
      dynamicCoverTheme: enabled,
    );
    final prefs = await _ensurePrefs();
    await prefs.setBool(_kDynamicCoverKey, enabled);
  }

  void applyDynamicCoverSeed(int? seedArgb) {
    if (!state.dynamicCoverTheme) return;
    _activeDynamicSeedArgb = seedArgb;
    if (seedArgb == null) {
      state = _buildResolvedState(
        packId: state.packId,
        themeMode: state.themeMode,
        cornerRadius: _hasCustomCornerRadius ? state.cornerRadius : null,
        showFormatBadges: state.showFormatBadges,
        showTrackDuration: state.showTrackDuration,
        compactListMode: state.compactListMode,
        useDynamicCoverGlow: state.useDynamicCoverGlow,
        startupTab: state.startupTab,
        progressBarStyle: state.progressBarStyle,
        showAlphabetScroller: state.showAlphabetScroller,
        reduceMotion: state.reduceMotion,
        dynamicCoverTheme: true,
      );
      return;
    }
    state = applyDynamicSeedToTokens(
      base: state,
      seedArgb: seedArgb,
    ).applyPureBlackIfNeeded();
  }

  void clearDynamicCoverSeed() => applyDynamicCoverSeed(null);

  /// Restores Lirvelo's recommended visual defaults cleanly without touching
  /// any library, playlist, favorite, or lyrics data.
  Future<void> resetToDefaults() async {
    _hasCustomCornerRadius = false;
    _activeDynamicSeedArgb = null;
    final brightness = _effectiveBrightnessFor(ThemeMode.system);
    state = LirveloThemePalette.wada255
        .forBrightness(brightness)
        .copyWith(
          themeMode: ThemeMode.system,
          progressBarStyle: ProgressBarStyle.thinLine,
          useDynamicCoverGlow: true,
          showFormatBadges: false,
          showTrackDuration: true,
          compactListMode: false,
          showAlphabetScroller: true,
          startupTab: _defaultTab,
          reduceMotion: false,
          animationSpeed: AnimationSpeed.normal,
          dynamicCoverTheme: false,
          isPureBlack: false,
          useLiquidGlass: false,
          clearDynamicSeed: true,
        );

    final prefs = await _ensurePrefs();
    await Future.wait([
      prefs.remove(_kPackIdKey),
      prefs.remove(_kThemeModeKey),
      prefs.remove(_kCornerRadiusKey),
      prefs.remove(_kFormatBadgesKey),
      prefs.remove(_kTrackDurationKey),
      prefs.remove(_kCompactListKey),
      prefs.remove(_kDynamicGlowKey),
      prefs.remove(_kStartupTabKey),
      prefs.remove(_kProgressStyleKey),
      prefs.remove(_kAlphabetScrollerKey),
      prefs.remove(_kReduceMotionKey),
      prefs.remove(_kDynamicCoverKey),
      prefs.remove(_kAnimationSpeedKey),
      prefs.remove(_kPureBlackKey),
      prefs.remove(_kLiquidGlassKey),
    ]);
  }
}
