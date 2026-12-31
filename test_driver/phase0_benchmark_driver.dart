import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver(
  responseDataCallback: (data) async {
    if (data == null) return;
    final outDir = Directory('build/perf');
    if (!outDir.existsSync()) {
      outDir.createSync(recursive: true);
    }
    final outFile = File('build/perf/phase0_benchmark_report.json');
    outFile.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
    stdout.writeln('Phase 0 benchmark report written to ${outFile.path}');
  },
);
