import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/playback/desktop_filters.dart';

void main() {
  String graph(List<double> gains, {double gain = 1, bool bypass = false}) =>
      desktopFilters(gains: gains, multiplier: gain, bypass: bypass);
  test(
    'Neutral, attenuated and bypassed playback have no positive gain stage',
    () {
      expect(graph([]), isEmpty);
      expect(graph([0, 0, 0, 0, 0], gain: 0.3), isEmpty);
      expect(graph([3], gain: 2, bypass: true), isEmpty);
    },
  );
  test('Five bands and ReplayGain are bounded and share one limiter', () {
    final chain = graph([16, -17, 1, 2, 3, 4], gain: 5);
    expect('equalizer='.allMatches(chain), hasLength(5));
    expect(chain, contains('g=12.0'));
    expect(chain, contains('g=-12.0'));
    expect(chain, contains('volume=12.000dB'));
    expect('alimiter'.allMatches(chain), hasLength(1));
    expect(graph([double.nan], gain: double.infinity), isEmpty);
  });
}
