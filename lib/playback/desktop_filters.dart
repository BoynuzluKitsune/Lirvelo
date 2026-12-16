import 'dart:math' as math;

const desktopBands = <double>[60, 230, 910, 3600, 14000];

String desktopFilters({
  required List<double> gains,
  required double multiplier,
  required bool bypass,
}) {
  if (bypass) return '';
  final filters = <String>[];
  var boost = false;
  for (var i = 0; i < math.min(gains.length, desktopBands.length); i++) {
    if (!gains[i].isFinite || gains[i] == 0) continue;
    final gain = gains[i].clamp(-12.0, 12.0);
    boost = boost || gain > 0;
    filters.add('equalizer=f=${desktopBands[i]}:t=o:w=1:g=$gain');
  }
  if (multiplier.isFinite && multiplier > 1) {
    final db = (20 * math.log(multiplier) / math.ln10).clamp(0.0, 12.0);
    filters.add('volume=${db.toStringAsFixed(3)}dB');
    boost = true;
  }
  if (boost) filters.add('alimiter=limit=0.98:level=false:latency=true');
  return filters.isEmpty ? '' : 'lavfi=[${filters.join(',')}]';
}
