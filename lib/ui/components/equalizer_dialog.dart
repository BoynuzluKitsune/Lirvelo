import 'package:lirvelo/ui/components/action_icons.dart';
import 'package:lirvelo/ui/components/motion_bottom_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lirvelo/l10n/app_strings.dart';
import 'package:lirvelo/playback/equalizer_controller.dart';
import 'package:lirvelo/settings/app_settings_controller.dart';
import 'package:lirvelo/theme/lirvelo_theme_tokens.dart';

Future<void> showEqualizerSheet(BuildContext context) {
  final tokens = LirveloThemeTokens.of(context);
  return showMotionBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: tokens.surfaceColor,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(tokens.radiusLg),
      ),
    ),
    builder: (_) => const EqualizerDialog(),
  );
}

class EqualizerDialog extends ConsumerStatefulWidget {
  const EqualizerDialog({super.key});

  static String formatFrequency(double hz, {bool turkishComma = false}) {
    if (hz >= 1000.0) {
      final khz = hz / 1000.0;
      final formatted = khz == khz.roundToDouble()
          ? khz.toStringAsFixed(0)
          : (turkishComma
                ? khz.toStringAsFixed(1).replaceAll('.', ',')
                : khz.toStringAsFixed(1));
      return '$formatted kHz';
    }
    return '${hz.round()} Hz';
  }

  static String formatDb(double db) {
    final normalized = db.abs() < 0.05 ? 0.0 : db;
    final sign = normalized > 0 ? '+' : '';
    return '$sign${normalized.toStringAsFixed(1)} dB';
  }

  @override
  ConsumerState<EqualizerDialog> createState() => _EqualizerDialogState();
}

class _EqualizerDialogState extends ConsumerState<EqualizerDialog> {
  EqualizerController? _eqController;

  @override
  void dispose() {
    _eqController?.persistBandGains();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = LirveloThemeTokens.of(context);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        12,
        20,
        20 + MediaQuery.viewPaddingOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top drag handle
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: tokens.borderColor,
                borderRadius: BorderRadius.circular(tokens.radiusPill),
              ),
            ),
          ),
          const SizedBox(height: 16),
          EqualizerPanel(
            frameless: false,
            onEqControllerReady: (c) => _eqController = c,
          ),
        ],
      ),
    );
  }
}

/// Reusable 5-band Equalizer controls shared by [EqualizerDialog] and
/// [AudioSettingsScreen] (Board 10-1).
class EqualizerPanel extends ConsumerStatefulWidget {
  const EqualizerPanel({
    super.key,
    this.frameless = true,
    this.onEqControllerReady,
  });

  final bool frameless;
  final ValueChanged<EqualizerController>? onEqControllerReady;

  @override
  ConsumerState<EqualizerPanel> createState() => _EqualizerPanelState();
}

class _EqualizerPanelState extends ConsumerState<EqualizerPanel> {
  EqualizerController? _eqController;

  @override
  void dispose() {
    if (widget.onEqControllerReady == null) {
      _eqController?.persistBandGains();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final eqState = ref.watch(equalizerControllerProvider);
    final eqController = ref.read(equalizerControllerProvider.notifier);
    _eqController = eqController;
    widget.onEqControllerReady?.call(eqController);
    final dspBypassed = ref.watch(
      appSettingsProvider.select((s) => s.disableBuiltInDsp),
    );
    final settingsController = ref.read(appSettingsProvider.notifier);
    final strings = ref.watch(stringsProvider);
    final tokens = LirveloThemeTokens.of(context);

    final controlsActive = eqState.enabled && !dspBypassed;
    final presetIds = <String>[
      ...EqualizerController.presets.keys,
      EqualizerController.presetCustom,
    ];

    final bandsContent = eqState.bandGains.length > 6
        ? SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: List.generate(eqState.bandGains.length, (i) {
                return SizedBox(
                  width: 64,
                  child: _BandSliderColumn(
                    index: i,
                    gainDb: eqState.bandGains[i],
                    freqHz: i < eqState.centerFrequenciesHz.length
                        ? eqState.centerFrequenciesHz[i]
                        : 0.0,
                    minDb: eqState.minDecibels,
                    maxDb: eqState.maxDecibels,
                    enabled: controlsActive,
                    turkishComma: strings.isTurkish,
                    tokens: tokens,
                    onChanged: (v) =>
                        eqController.setBandGain(i, v, persist: false),
                    onChangeEnd: (_) =>
                        eqController.persistBandGains(force: true),
                  ),
                );
              }),
            ),
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 34,
                height: 152,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final tick in const ['+12', '0', '-12'])
                      Text(
                        tick,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                          fontFeatures: kTabularFigures,
                          color: tokens.subtextColor.withValues(alpha: 0.78),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              ...List.generate(eqState.bandGains.length, (i) {
                return Expanded(
                  child: _BandSliderColumn(
                    index: i,
                    gainDb: eqState.bandGains[i],
                    freqHz: i < eqState.centerFrequenciesHz.length
                        ? eqState.centerFrequenciesHz[i]
                        : 0.0,
                    minDb: eqState.minDecibels,
                    maxDb: eqState.maxDecibels,
                    enabled: controlsActive,
                    turkishComma: strings.isTurkish,
                    tokens: tokens,
                    onChanged: (v) =>
                        eqController.setBandGain(i, v, persist: false),
                    onChangeEnd: (_) =>
                        eqController.persistBandGains(force: true),
                  ),
                );
              }),
            ],
          );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (!widget.frameless) ...[
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: tokens.accentColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(tokens.radiusSm),
                ),
                child: Icon(
                  ActionIcons.equalizer,
                  size: 20,
                  color: tokens.accentColor,
                ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Text(
                strings.equalizerTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tokens.displayStyle(
                  fontSize: widget.frameless ? 15.5 : 18,
                  fontWeight: FontWeight.w700,
                  color: tokens.textColor,
                ),
              ),
            ),
            IconButton(
              key: const Key('eq_reset_flat_button'),
              tooltip: strings.eqResetFlat,
              onPressed: () {
                HapticFeedback.lightImpact();
                eqController.resetFlat();
              },
              icon: Icon(
                Icons.refresh_rounded,
                color: tokens.subtextColor,
                size: 20,
              ),
            ),
            Switch(
              key: const Key('eq_master_switch'),
              value: eqState.enabled,
              activeTrackColor: tokens.accentColor,
              activeThumbColor: tokens.onAccentColor,
              onChanged: (val) {
                HapticFeedback.selectionClick();
                eqController.setEnabled(val);
              },
            ),
          ],
        ),
        if (dspBypassed) ...[
          const SizedBox(height: 10),
          Container(
            key: const Key('eq_dsp_bypassed_banner'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: tokens.elevatedSurfaceColor,
              borderRadius: BorderRadius.circular(tokens.radiusMd),
              border: Border.all(
                color: tokens.borderColor.withValues(alpha: 0.65),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  ActionIcons.info,
                  size: 18,
                  color: tokens.accentColor,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    strings.eqDspBypassedBanner,
                    style: tokens.bodyStyle(
                      fontSize: 12,
                      color: tokens.textColor,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  key: const Key('eq_reenable_dsp_button'),
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    settingsController.setDisableBuiltInDsp(false);
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: tokens.accentColor,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    strings.eqReenableDsp,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < presetIds.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                _PresetPill(
                  label: strings.eqPresetLabel(presetIds[i]),
                  selected: eqState.presetName == presetIds[i],
                  tokens: tokens,
                  onTap: presetIds[i] == EqualizerController.presetCustom
                      ? null
                      : () {
                          HapticFeedback.selectionClick();
                          eqController.selectPreset(presetIds[i]);
                        },
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        AnimatedOpacity(
          duration: LirveloMotionSpec.of(context).fastFade,
          curve: LirveloMotionSpec.curveStandard,
          opacity: controlsActive ? 1.0 : 0.45,
          child: widget.frameless
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: bandsContent,
                )
              : Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.elevatedSurfaceColor,
                    borderRadius: BorderRadius.circular(tokens.radiusMd),
                    border: Border.all(color: tokens.borderColor),
                  ),
                  child: bandsContent,
                ),
        ),
      ],
    );
  }
}

class _PresetPill extends StatelessWidget {
  const _PresetPill({
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final LirveloThemeTokens tokens;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? tokens.accentColor : tokens.elevatedSurfaceColor,
      borderRadius: BorderRadius.circular(tokens.radiusPill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(tokens.radiusPill),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(tokens.radiusPill),
            border: Border.all(
              color: selected ? tokens.accentColor : tokens.borderColor,
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: tokens.bodyStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: selected ? tokens.onAccentColor : tokens.textColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _BandSliderColumn extends StatelessWidget {
  const _BandSliderColumn({
    required this.index,
    required this.gainDb,
    required this.freqHz,
    required this.minDb,
    required this.maxDb,
    required this.enabled,
    required this.turkishComma,
    required this.tokens,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final int index;
  final double gainDb;
  final double freqHz;
  final double minDb;
  final double maxDb;
  final bool enabled;
  final bool turkishComma;
  final LirveloThemeTokens tokens;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final safeGain = gainDb.clamp(minDb, maxDb).toDouble();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          EqualizerDialog.formatDb(safeGain),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            fontFeatures: kTabularFigures,
            color: enabled ? tokens.accentColor : tokens.subtextColor,
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 152,
          child: RotatedBox(
            quarterTurns: 3,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3.5,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              ),
              child: Slider(
                key: Key('eq_band_slider_$index'),
                value: safeGain,
                min: minDb,
                max: maxDb,
                activeColor: tokens.accentColor,
                inactiveColor: tokens.borderColor,
                semanticFormatterCallback: (v) =>
                    '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)} dB',
                onChanged: enabled ? onChanged : null,
                onChangeEnd: enabled ? onChangeEnd : null,
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          EqualizerDialog.formatFrequency(freqHz, turkishComma: turkishComma),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            fontFeatures: kTabularFigures,
            color: tokens.subtextColor,
          ),
        ),
      ],
    );
  }
}
