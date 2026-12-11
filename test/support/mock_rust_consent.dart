import 'package:flutter_test/flutter_test.dart';
import 'package:lirvelo/src/rust/frb_generated.dart';

class ConsentRustApi implements RustLibApi {
  bool granted = false;

  @override
  void crateApiSimpleSetOnlineConsent({required bool granted}) {
    this.granted = granted;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ConsentRustApi mockRustConsent() {
  final api = ConsentRustApi();
  RustLib.initMock(api: api);
  addTearDown(RustLib.dispose);
  return api;
}
