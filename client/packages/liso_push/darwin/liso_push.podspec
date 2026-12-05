# SPDX-License-Identifier: AGPL-3.0-only
Pod::Spec.new do |s|
  s.name             = 'liso_push'
  s.version          = '0.1.0'
  s.summary          = 'Liso push wake-ups (APNs, UserNotifications) for iOS and macOS.'
  s.description      = 'Content-free APNs wake-ups for Liso agent approvals on iOS and macOS, without Firebase.'
  s.homepage         = 'https://lisovault.com'
  s.license          = { :type => 'AGPL-3.0-only' }
  s.authors          = 'Liso contributors'
  s.source           = { :path => '.' }
  s.source_files     = 'liso_push/Sources/liso_push/**/*.swift'
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '12.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version = '5.0'
end
