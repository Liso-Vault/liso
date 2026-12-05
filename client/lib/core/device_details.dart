// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:io' show Platform;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:liso_sdk/liso_sdk.dart';

// Set by `flutter build`/`flutter run` from pubspec.yaml's version.
const String _buildName = String.fromEnvironment(
  'FLUTTER_BUILD_NAME',
  defaultValue: '0.0.0',
);
const String _buildNumber = String.fromEnvironment('FLUTTER_BUILD_NUMBER');

/// What this device reports about itself on the Devices screen of the account's other devices.
/// It is written end-to-end encrypted to the personal vault (see [DeviceService.publishDetails]);
/// nothing here leaves the account in plaintext. No hardware identifiers (serials, vendor ids,
/// GUIDs) are read.
Future<DeviceDetails> collectDeviceDetails({
  DeviceInfoPlugin? plugin,
}) async {
  final info = plugin ?? DeviceInfoPlugin();
  final common = (
    appVersion: _buildName == '0.0.0' ? null : _buildName,
    appBuild: _buildNumber.isEmpty ? null : _buildNumber,
    locale: PlatformDispatcher.instance.locale.toLanguageTag(),
    timeZone: DateTime.now().timeZoneName,
  );
  if (kIsWeb) {
    final w = await info.webBrowserInfo;
    final ua = w.userAgent ?? '';
    final os = parseUserAgentOs(ua);
    return DeviceDetails(
      browser: _browserName(w.browserName),
      browserVersion: parseBrowserVersion(w.browserName, ua),
      os: os.$1,
      osVersion: os.$2,
      formFactor: 'browser',
      appVersion: common.appVersion,
      appBuild: common.appBuild,
      locale: common.locale,
      timeZone: common.timeZone,
    );
  }
  if (Platform.isIOS) {
    final i = await info.iosInfo;
    final ipad = i.model.toLowerCase().contains('ipad');
    return DeviceDetails(
      manufacturer: 'Apple',
      model: _nonEmpty(i.modelName) ?? i.model,
      os: i.systemName,
      osVersion: i.systemVersion,
      formFactor: ipad ? 'tablet' : 'phone',
      appVersion: common.appVersion,
      appBuild: common.appBuild,
      locale: common.locale,
      timeZone: common.timeZone,
    );
  }
  if (Platform.isAndroid) {
    final a = await info.androidInfo;
    return DeviceDetails(
      manufacturer: _titleCase(a.manufacturer),
      model: a.model,
      os: 'Android',
      osVersion: a.version.release,
      formFactor: _isTabletSized() ? 'tablet' : 'phone',
      appVersion: common.appVersion,
      appBuild: common.appBuild,
      locale: common.locale,
      timeZone: common.timeZone,
    );
  }
  if (Platform.isMacOS) {
    final m = await info.macOsInfo;
    final v = [
      m.majorVersion,
      m.minorVersion,
      if (m.patchVersion > 0) m.patchVersion,
    ].join('.');
    return DeviceDetails(
      manufacturer: 'Apple',
      model: _nonEmpty(m.modelName) ?? m.model,
      os: 'macOS',
      osVersion: v,
      hostname: _nonEmpty(m.computerName),
      formFactor: 'desktop',
      appVersion: common.appVersion,
      appBuild: common.appBuild,
      locale: common.locale,
      timeZone: common.timeZone,
    );
  }
  if (Platform.isWindows) {
    final w = await info.windowsInfo;
    // The registry still says "Windows 10" on Windows 11; build 22000 is the first Windows 11.
    var product = w.productName;
    if (w.buildNumber >= 22000) {
      product = product.replaceFirst('Windows 10', 'Windows 11');
    }
    return DeviceDetails(
      os: _nonEmpty(product) ?? 'Windows',
      osVersion: [
        if (w.displayVersion.isNotEmpty) w.displayVersion,
        '(${w.buildNumber})',
      ].join(' '),
      hostname: _nonEmpty(w.computerName),
      formFactor: 'desktop',
      appVersion: common.appVersion,
      appBuild: common.appBuild,
      locale: common.locale,
      timeZone: common.timeZone,
    );
  }
  final l = await info.linuxInfo;
  String? host;
  try {
    host = _nonEmpty(Platform.localHostname);
  } on Object {
    host = null;
  }
  return DeviceDetails(
    os: _nonEmpty(l.name) ?? 'Linux',
    osVersion: l.versionId,
    hostname: host,
    formFactor: 'desktop',
    appVersion: common.appVersion,
    appBuild: common.appBuild,
    locale: common.locale,
    timeZone: common.timeZone,
  );
}

String? _nonEmpty(String? s) {
  final t = s?.trim();
  return t == null || t.isEmpty ? null : t;
}

String _titleCase(String s) =>
    s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

bool _isTabletSized() {
  final views = PlatformDispatcher.instance.views;
  if (views.isEmpty) return false;
  final v = views.first;
  final size = v.physicalSize / v.devicePixelRatio;
  return size.shortestSide >= 600;
}

String? _browserName(BrowserName b) => switch (b) {
  BrowserName.firefox => 'Firefox',
  BrowserName.samsungInternet => 'Samsung Internet',
  BrowserName.opera => 'Opera',
  BrowserName.msie => 'Internet Explorer',
  BrowserName.edge => 'Edge',
  BrowserName.chrome => 'Chrome',
  BrowserName.safari => 'Safari',
  BrowserName.unknown => null,
};

/// The browser's major.minor version from its user agent ("131.0"), or null.
@visibleForTesting
String? parseBrowserVersion(BrowserName b, String ua) {
  final pattern = switch (b) {
    BrowserName.firefox => r'Firefox/([\d.]+)',
    BrowserName.samsungInternet => r'SamsungBrowser/([\d.]+)',
    BrowserName.opera => r'(?:OPR|Opera)/([\d.]+)',
    BrowserName.msie => r'(?:MSIE |rv:)([\d.]+)',
    BrowserName.edge => r'Edg(?:e|A|iOS)?/([\d.]+)',
    BrowserName.chrome => r'(?:Chrome|CriOS)/([\d.]+)',
    BrowserName.safari => r'Version/([\d.]+)',
    BrowserName.unknown => null,
  };
  if (pattern == null) return null;
  final m = RegExp(pattern).firstMatch(ua);
  if (m == null) return null;
  final parts = m.group(1)!.split('.');
  return parts.length > 1 ? '${parts[0]}.${parts[1]}' : parts[0];
}

/// Operating system and version from a user agent, e.g. ("macOS", "10.15.7"). Browsers freeze
/// some of these (macOS at 10.15.7, Windows at 10), so they are a hint, not the truth.
@visibleForTesting
(String?, String?) parseUserAgentOs(String ua) {
  RegExpMatch? m;
  if ((m = RegExp(r'(?:iPhone|CPU) OS ([\d_]+)').firstMatch(ua)) != null) {
    final ipad = ua.contains('iPad');
    return (ipad ? 'iPadOS' : 'iOS', m!.group(1)!.replaceAll('_', '.'));
  }
  if ((m = RegExp(r'Android ([\d.]+)').firstMatch(ua)) != null) {
    return ('Android', m!.group(1));
  }
  if ((m = RegExp(r'Mac OS X ([\d_.]+)').firstMatch(ua)) != null) {
    return ('macOS', m!.group(1)!.replaceAll('_', '.'));
  }
  if (ua.contains('Windows NT')) return ('Windows', null);
  if (ua.contains('CrOS')) return ('ChromeOS', null);
  if (ua.contains('Linux')) return ('Linux', null);
  return (null, null);
}
