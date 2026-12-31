import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/core/app_logger.dart';
import 'package:lirvelo/playback/playback_backend.dart';

class EqualizerState {
  const EqualizerState({
    this.enabled = false,
    this.presetName = EqualizerController.presetFlat,
    this.bandGains = const [0.0, 0.0, 0.0, 0.0, 0.0],
    this.centerFrequenciesHz = const [60.0, 230.0, 910.0, 3600.0, 14000.0],
    this.minDecibels = -12.0,
    this.maxDecibels = 12.0,
    this.isSupported = true,
  });

  final bool enabled;
  final String presetName;
  final List<double> bandGains;
  final List<double> centerFrequenciesHz;
  final double minDecibels;
  final double maxDecibels;
  final bool isSupported;

  EqualizerState copyWith({
    bool? enabled,
    String? presetName,
    List<double>? bandGains,
    List<double>? centerFrequenciesHz,
    double? minDecibels,
    double? maxDecibels,
    bool? isSupported,
  }) {
    return EqualizerState(
      enabled: enabled ?? this.enabled,
      presetName: presetName ?? this.presetName,
      bandGains: bandGains ?? this.bandGains,
      centerFrequenciesHz: centerFrequenciesHz ?? this.centerFrequenciesHz,
      minDecibels: minDecibels ?? this.minDecibels,
      maxDecibels: maxDecibels ?? this.maxDecibels,
      isSupported: isSupported ?? this.isSupported,
    );
  }
}

final equalizerControllerProvider =
    NotifierProvider<EqualizerController, EqualizerState>(
      EqualizerController.new,
    );

class EqualizerController extends Notifier<EqualizerState> {
  static const _kEnabledKey = 'eq_enabled';
  static const _kPresetKey = 'eq_preset';
  static const _kBandGainsKey = 'eq_band_gains';

  static const String presetFlat = 'flat';
  static const String presetBassBoost = 'bass_boost';
  static const String presetVocal = 'vocal';
  static const String presetRock = 'rock';
  static const String presetElectronic = 'electronic';
  static const String presetCustom = 'custom';

  static const List<double> defaultCenterFrequenciesHz = [
    60.0,
    230.0,
    910.0,
    3600.0,
    14000.0,
  ];

  static const Map<String, List<double>> presets = {
    presetFlat: [0.0, 0.0, 0.0, 0.0, 0.0],
    presetBassBoost: [6.0, 4.0, 0.0, 1.0, 2.0],
    presetVocal: [-2.0, 2.0, 5.0, 3.0, -1.0],
    presetRock: [4.0, 2.0, -1.0, 3.0, 5.0],
    presetElectronic: [5.0, 3.0, 0.0, 2.0, 4.0],
  };

  static const Map<String, String> _legacyPresetMap = {
    'Flat': presetFlat,
    'flat': presetFlat,
    'Bass Boost': presetBassBoost,
    'bass_boost': presetBassBoost,
    'Vocal': presetVocal,
    'vocal': presetVocal,
    'Rock': presetRock,
    'rock': presetRock,
    'Electronic': presetElectronic,
    'electronic': presetElectronic,
    'Custom': presetCustom,
    'custom': presetCustom,
  };

  static String normalizePresetId(String? raw) {
    if (raw == null) return presetFlat;
    final trimmed = raw.trim();
    return _legacyPresetMap[trimmed] ?? presetFlat;
  }

  /// Linearly interpolates [baseGains] to [targetBandCount] bands and clamps
  /// every value to `[minDb, maxDb]`.
  static List<double> interpolatePreset(
    List<double> baseGains,
    int targetBandCount, {
    double minDb = -12.0,
    double maxDb = 12.0,
  }) {
    if (targetBandCount <= 0 || baseGains.isEmpty) return const [];
    if (targetBandCount == baseGains.length) {
      return baseGains
          .map((g) => g.clamp(minDb, maxDb).toDouble())
          .toList(growable: false);
    }
    if (targetBandCount == 1) {
      return [baseGains[baseGains.length ~/ 2].clamp(minDb, maxDb).toDouble()];
    }
    final lastBaseIdx = baseGains.length - 1;
    final lastTargetIdx = targetBandCount - 1;
    return List<double>.generate(targetBandCount, (i) {
      final pos = (i / lastTargetIdx) * lastBaseIdx;
      final low = pos.floor();
      final high = pos.ceil();
      final t = pos - low;
      final raw = baseGains[low] + (baseGains[high] - baseGains[low]) * t;
      final rounded = (raw * 10.0).roundToDouble() / 10.0;
      return rounded.clamp(minDb, maxDb).toDouble();
    }, growable: false);
  }

  Future<void>? _pendingIo;
  bool _prefsLoaded = false;
  bool _hasPendingBandPersist = false;

  @visibleForTesting
  Future<void> waitForPendingIo() async {
    while (_pendingIo != null) {
      await _pendingIo;
    }
  }

  /// Re-queries the active backend for hardware equalizer capabilities
  /// (e.g. after leaving Android audio offload or DSP bypass mode).
  Future<void> refreshDeviceInfo() {
    if (!ref.mounted) return Future<void>.value();
    final backend = ref.read(activePlaybackBackendProvider);
    if (backend == null) return Future<void>.value();
    final future = _syncWithBackend(backend);
    _trackIo(future);
    return future;
  }

  void _trackIo(Future<void> future) {
    final chained = (_pendingIo ?? Future<void>.value())
        .catchError((Object _) {})
        .then((_) => future);
    _pendingIo = chained;
    chained.whenComplete(() {
      if (identical(_pendingIo, chained)) {
        _pendingIo = null;
      }
    });
  }

  @override
  EqualizerState build() {
    _prefsLoaded = false;
    ref.listen(activePlaybackBackendProvider, (prev, next) {
      if (next != null && !identical(prev, next)) {
        _trackIo(_syncWithBackend(next));
      }
    });
    _trackIo(_loadFromPrefs());
    return const EqualizerState();
  }

  Future<void> _loadFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted) return;

      final enabled = prefs.getBool(_kEnabledKey) ?? false;
      final rawPreset = prefs.getString(_kPresetKey);
      final presetId = normalizePresetId(rawPreset);
      if (rawPreset != null && rawPreset != presetId) {
        await prefs.setString(_kPresetKey, presetId);
      }
      final gainsStr = prefs.getStringList(_kBandGainsKey);

      final backend = ref.read(activePlaybackBackendProvider);
      final info = await backend?.getEqualizerInfo();
      if (!ref.mounted) return;

      final freqs = (info != null && info.bandCount > 0)
          ? (info.centerFrequenciesHz.length == info.bandCount
                ? List<double>.unmodifiable(info.centerFrequenciesHz)
                : defaultCenterFrequenciesHz)
          : defaultCenterFrequenciesHz;
      final bandCount = (info != null && info.bandCount > 0)
          ? info.bandCount
          : 5;
      final minDb = (info != null && info.maxDecibels > info.minDecibels)
          ? info.minDecibels
          : -12.0;
      final maxDb = (info != null && info.maxDecibels > info.minDecibels)
          ? info.maxDecibels
          : 12.0;
      final isSupported = info != null || backend == null;

      List<double> gains;
      if (gainsStr != null && gainsStr.length == bandCount) {
        gains = gainsStr
            .map(
              (s) => (double.tryParse(s) ?? 0.0).clamp(minDb, maxDb).toDouble(),
            )
            .toList(growable: false);
      } else if (presets.containsKey(presetId)) {
        gains = interpolatePreset(
          presets[presetId]!,
          bandCount,
          minDb: minDb,
          maxDb: maxDb,
        );
      } else if (gainsStr != null && gainsStr.isNotEmpty) {
        final parsed = gainsStr
            .map((s) => double.tryParse(s) ?? 0.0)
            .toList(growable: false);
        gains = interpolatePreset(
          parsed,
          bandCount,
          minDb: minDb,
          maxDb: maxDb,
        );
      } else {
        gains = List<double>.filled(bandCount, 0.0, growable: false);
      }

      state = EqualizerState(
        enabled: enabled,
        presetName: presetId,
        bandGains: gains,
        centerFrequenciesHz: freqs,
        minDecibels: minDb,
        maxDecibels: maxDb,
        isSupported: isSupported,
      );
      _prefsLoaded = true;

      await backend?.applyEqualizer(
        enabled: state.enabled,
        bandGainsDb: state.bandGains,
      );
    } catch (e, st) {
      _prefsLoaded = true;
      appLog(
        'EqualizerController',
        'Failed to load equalizer preferences',
        e,
        st,
      );
    }
  }

  Future<void> _syncWithBackend(PlaybackBackend backend) async {
    if (!_prefsLoaded) return;
    try {
      final info = await backend.getEqualizerInfo();
      if (!ref.mounted) return;
      if (info != null && info.bandCount > 0) {
        final minDb = info.maxDecibels > info.minDecibels
            ? info.minDecibels
            : state.minDecibels;
        final maxDb = info.maxDecibels > info.minDecibels
            ? info.maxDecibels
            : state.maxDecibels;
        final freqs = info.centerFrequenciesHz.length == info.bandCount
            ? List<double>.unmodifiable(info.centerFrequenciesHz)
            : state.centerFrequenciesHz;
        final List<double> gains;
        if (state.bandGains.length == info.bandCount) {
          gains = state.bandGains
              .map((g) => g.clamp(minDb, maxDb).toDouble())
              .toList(growable: false);
        } else if (presets.containsKey(state.presetName)) {
          gains = interpolatePreset(
            presets[state.presetName]!,
            info.bandCount,
            minDb: minDb,
            maxDb: maxDb,
          );
        } else {
          gains = interpolatePreset(
            state.bandGains,
            info.bandCount,
            minDb: minDb,
            maxDb: maxDb,
          );
        }
        state = state.copyWith(
          bandGains: gains,
          centerFrequenciesHz: freqs,
          minDecibels: minDb,
          maxDecibels: maxDb,
          isSupported: true,
        );
      }
      await backend.applyEqualizer(
        enabled: state.enabled,
        bandGainsDb: state.bandGains,
      );
    } catch (e, st) {
      appLog(
        'EqualizerController',
        'Failed to sync equalizer with backend',
        e,
        st,
      );
    }
  }

  Future<void> _savePrefs(EqualizerState snapshot) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kEnabledKey, snapshot.enabled);
      await prefs.setString(_kPresetKey, snapshot.presetName);
      await prefs.setStringList(
        _kBandGainsKey,
        snapshot.bandGains.map((g) => g.toStringAsFixed(1)).toList(),
      );
    } catch (e, st) {
      appLog(
        'EqualizerController',
        'Failed to save equalizer preferences',
        e,
        st,
      );
    }
  }

  Future<void> _applyToBackend(EqualizerState snapshot) async {
    try {
      final backend = ref.read(activePlaybackBackendProvider);
      await backend?.applyEqualizer(
        enabled: snapshot.enabled,
        bandGainsDb: snapshot.bandGains,
      );
    } catch (e, st) {
      appLog(
        'EqualizerController',
        'Failed to apply equalizer to backend',
        e,
        st,
      );
    }
  }

  Future<void> _saveAndApply() async {
    final snapshot = state;
    await _savePrefs(snapshot);
    await _applyToBackend(snapshot);
  }

  void setEnabled(bool enabled) {
    _hasPendingBandPersist = false;
    state = state.copyWith(enabled: enabled);
    _trackIo(_saveAndApply());
  }

  void selectPreset(String name) {
    final presetId = normalizePresetId(name);
    final baseGains = presets[presetId];
    if (baseGains == null) return;
    final adapted = interpolatePreset(
      baseGains,
      state.bandGains.length,
      minDb: state.minDecibels,
      maxDb: state.maxDecibels,
    );
    _hasPendingBandPersist = false;
    state = state.copyWith(presetName: presetId, bandGains: adapted);
    _trackIo(_saveAndApply());
  }

  void setBandGain(int index, double gainDb, {bool persist = true}) {
    if (index < 0 || index >= state.bandGains.length) return;
    final newGains = List<double>.from(state.bandGains);
    newGains[index] = gainDb
        .clamp(state.minDecibels, state.maxDecibels)
        .toDouble();
    final updated = state.copyWith(
      presetName: presetCustom,
      bandGains: List<double>.unmodifiable(newGains),
    );
    state = updated;
    if (persist) {
      _hasPendingBandPersist = false;
      _trackIo(_saveAndApply());
    } else {
      _hasPendingBandPersist = true;
      _trackIo(_applyToBackend(updated));
    }
  }

  void persistBandGains({bool force = false}) {
    if (!force && !_hasPendingBandPersist) return;
    _hasPendingBandPersist = false;
    final snapshot = state;
    _trackIo(_savePrefs(snapshot));
  }

  void resetFlat() {
    _hasPendingBandPersist = false;
    state = state.copyWith(
      presetName: presetFlat,
      bandGains: List<double>.filled(
        state.bandGains.length,
        0.0,
        growable: false,
      ),
    );
    _trackIo(_saveAndApply());
  }
}
