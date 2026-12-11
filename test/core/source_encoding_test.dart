import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _signatures = [
  'â€',
  'Ã¼',
  'Ã§',
  'Ã¶',
  'Ã‡',
  'Ä±',
  'Ä°',
  'ÄŸ',
  'Äž',
  'ÅŸ',
  'Åž',
  'Â ',
  'ï»¿',
  'ðŸ',
  '\uFFFD',
];

Iterable<String> _encodingProblems(List<int> bytes) sync* {
  final String source;
  try {
    source = utf8.decode(bytes);
  } on FormatException {
    yield 'invalid UTF-8';
    return;
  }
  // A leading BOM is stripped by the UTF-8 decoder. The mojibake
  // spelling of the BOM is still checked like any other signature.
  for (final signature in _signatures) {
    if (source.contains(signature)) yield signature;
  }
}

void main() {
  test('encoding check distinguishes valid Unicode from corruption', () {
    expect(
      _encodingProblems(utf8.encode('Çığ, İÖŞÜ, •, café, Âge, 日本語, 🎵')),
      isEmpty,
    );
    expect(_encodingProblems([0xc3, 0x28]), ['invalid UTF-8']);
    for (final signature in _signatures) {
      expect(_encodingProblems(utf8.encode('A${signature}B')), [signature]);
    }
  });

  test('all lib files use strict UTF-8 without mojibake', () {
    final problems = <String>[];
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      for (final problem in _encodingProblems(file.readAsBytesSync())) {
        problems.add('${file.path}: $problem');
      }
    }
    expect(problems, isEmpty);
  });
}
