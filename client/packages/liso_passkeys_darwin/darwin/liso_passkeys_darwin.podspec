# SPDX-License-Identifier: AGPL-3.0-only
Pod::Spec.new do |s|
  s.name             = 'liso_passkeys_darwin'
  s.version          = '0.1.0'
  s.summary          = 'Liso passkey unlock (ASAuthorization + WebAuthn PRF) for iOS and macOS.'
  s.description      = 'Liso passkey unlock (ASAuthorization + WebAuthn PRF) for iOS 18+ and macOS 15+.'
  s.homepage         = 'https://lisovault.com'
  s.license          = { :type => 'AGPL-3.0-only' }
  s.authors          = 'Liso contributors'
  s.source           = { :path => '.' }
  s.source_files     = 'liso_passkeys_darwin/Sources/liso_passkeys_darwin/**/*.swift'
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '12.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version = '5.0'
end
