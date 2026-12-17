import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lirvelo/src/rust/api/simple.dart';
import 'package:lirvelo/core/app_logger.dart';

const onlineConsentKey = 'online_consent_granted';
final _onlineConsent = ValueNotifier(false);
ValueListenable<bool> get onlineConsent => _onlineConsent;

class ConsentHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _ConsentHttpClient(super.createHttpClient(context));
}

class _ConsentHttpClient implements HttpClient {
  _ConsentHttpClient(this._client) {
    findProxy = null;
  }

  final HttpClient _client;

  @override
  set findProxy(String Function(Uri)? resolveProxy) {
    // The SDK consults this hook before acquiring a connection, including redirects.
    _client.findProxy = (uri) {
      if (!_onlineConsent.value || uri.scheme != 'https') {
        throw HttpException('Online request blocked', uri: uri);
      }
      return resolveProxy?.call(uri) ?? 'DIRECT';
    };
  }

  @override
  Duration get idleTimeout => _client.idleTimeout;
  @override
  set idleTimeout(Duration value) => _client.idleTimeout = value;

  @override
  Duration? get connectionTimeout => _client.connectionTimeout;
  @override
  set connectionTimeout(Duration? value) => _client.connectionTimeout = value;

  @override
  int? get maxConnectionsPerHost => _client.maxConnectionsPerHost;
  @override
  set maxConnectionsPerHost(int? value) =>
      _client.maxConnectionsPerHost = value;

  @override
  bool get autoUncompress => _client.autoUncompress;
  @override
  set autoUncompress(bool value) => _client.autoUncompress = value;

  @override
  String? get userAgent => _client.userAgent;
  @override
  set userAgent(String? value) => _client.userAgent = value;

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) => _client.open(method, host, port, path);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _client.openUrl(method, url);

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open('GET', host, port, path);

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open('HEAD', host, port, path);

  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open('POST', host, port, path);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open('PUT', host, port, path);

  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open('DELETE', host, port, path);

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open('PATCH', host, port, path);

  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);

  @override
  set authenticate(Future<bool> Function(Uri, String, String?)? value) =>
      _client.authenticate = value;

  @override
  set authenticateProxy(
    Future<bool> Function(String, int, String, String?)? value,
  ) => _client.authenticateProxy = value;

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(Uri, String?, int?)? value,
  ) => _client.connectionFactory = value;

  @override
  set badCertificateCallback(
    bool Function(X509Certificate, String, int)? value,
  ) => _client.badCertificateCallback = value;

  @override
  set keyLog(Function(String)? value) => _client.keyLog = value;

  @override
  void addCredentials(
    Uri url,
    String realm,
    HttpClientCredentials credentials,
  ) => _client.addCredentials(url, realm, credentials);

  @override
  void addProxyCredentials(
    String host,
    int port,
    String realm,
    HttpClientCredentials credentials,
  ) => _client.addProxyCredentials(host, port, realm, credentials);

  @override
  void close({bool force = false}) => _client.close(force: force);
}

void _applyConsent(bool granted) {
  setOnlineConsent(granted: granted);
  _onlineConsent.value = granted;
}

@visibleForTesting
void setOnlineConsentForTest(bool granted) {
  _onlineConsent.value = granted;
}

Future<void> loadOnlineConsent() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    _applyConsent(prefs.get(onlineConsentKey) == true);
  } catch (error, stack) {
    appLog(
      'OnlineConsent',
      'Could not read online access preference',
      error,
      stack,
    );
  }
}

Future<void> _pendingWrite = Future.value();
int _consentRevision = 0;

Future<void> updateOnlineConsent(bool granted) {
  final revision = ++_consentRevision;
  if (!granted) _applyConsent(false);
  final previous = _pendingWrite;
  return _pendingWrite = _storeConsent(previous, granted, revision);
}

Future<void> _storeConsent(
  Future<void> previous,
  bool granted,
  int revision,
) async {
  await previous;
  try {
    final prefs = await SharedPreferences.getInstance();
    if (await prefs.setBool(onlineConsentKey, granted) &&
        granted &&
        revision == _consentRevision) {
      _applyConsent(true);
    }
  } catch (error, stack) {
    appLog(
      'OnlineConsent',
      'Could not save online access preference',
      error,
      stack,
    );
  }
}
