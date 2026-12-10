import AuthenticationServices
import Cocoa
import FlutterMacOS
import Security

/// `com.liso.app/autofill` on macOS: syncs unlocked credentials to the shared Keychain
/// (`com.liso.app.autofill`) and `ASCredentialIdentityStore` so macOS AutoFill can fill logins
/// across Safari and native Mac apps. Storage is shared with the extension:
/// client/apple/AutoFillShared/LisoAutoFillStore.swift. macOS credential providers cannot
/// save passwords, so there are never pending saves here.
final class LisoAutoFillPlugin: NSObject, FlutterPlugin {
  private var turnOnPromptDidNotEnable = false

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.liso.app/autofill", binaryMessenger: registrar.messenger)
    registrar.addMethodCallDelegate(LisoAutoFillPlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      if #available(macOS 11.0, *) {
        result(true)
      } else {
        result(false)
      }
    case "isEnabled":
      if #available(macOS 11.0, *) {
        ASCredentialIdentityStore.shared.getState { state in
          LisoAutoFillIdentities.noteState(enabled: state.isEnabled)
          DispatchQueue.main.async {
            result(state.isEnabled)
          }
        }
      } else {
        result(false)
      }
    case "openSettings":
      openAutoFillSettings(result: result)
    case "syncCredentials":
      let args = call.arguments as? [String: Any]
      let creds = (args?["credentials"] as? [[String: Any]]) ?? []
      let passkeys = (args?["passkeys"] as? [[String: Any]]) ?? []
      saveCredentials(creds, passkeys: passkeys) { error in
        DispatchQueue.main.async {
          if let error = error {
            result(
              FlutterError(
                code: "autofill_sync_error", message: error.localizedDescription, details: nil))
          } else {
            result(nil)
          }
        }
      }
    case "clearCredentials":
      clearCredentials {
        DispatchQueue.main.async {
          result(nil)
        }
      }
    case "peekPendingSaves":
      result([])
    case "ackPendingSaves":
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func openAutoFillSettings(result: @escaping FlutterResult) {
    guard #available(macOS 11.0, *) else {
      openFallbackSystemSettings(result: result)
      return
    }
    ASCredentialIdentityStore.shared.getState { [weak self] state in
      DispatchQueue.main.async {
        guard let self = self else {
          result(false)
          return
        }
        if state.isEnabled {
          self.turnOnPromptDidNotEnable = false
        } else if !self.turnOnPromptDidNotEnable {
          if #available(macOS 15.0, *) {
            let startedAt = Date()
            ASSettingsHelper.requestToTurnOnCredentialProviderExtension { enabled in
              DispatchQueue.main.async {
                if enabled {
                  self.turnOnPromptDidNotEnable = false
                  result(true)
                } else {
                  self.turnOnPromptDidNotEnable = true
                  if Date().timeIntervalSince(startedAt) < 0.25 {
                    self.openCredentialProviderSettings(result: result)
                  } else {
                    result(false)
                  }
                }
              }
            }
            return
          }
        }
        self.openCredentialProviderSettings(result: result)
      }
    }
  }

  private func openCredentialProviderSettings(result: @escaping FlutterResult) {
    if #available(macOS 14.0, *) {
      ASSettingsHelper.openCredentialProviderAppSettings { error in
        DispatchQueue.main.async {
          if error == nil {
            result(true)
            return
          }
          self.openFallbackSystemSettings(result: result)
        }
      }
    } else {
      openFallbackSystemSettings(result: result)
    }
  }

  private func openFallbackSystemSettings(result: @escaping FlutterResult) {
    let urls = [
      "x-apple.systempreferences:com.apple.Passwords-Settings.extension",
      "x-apple.systempreferences:com.apple.preference.security",
    ]
    for raw in urls {
      if let url = URL(string: raw), NSWorkspace.shared.open(url) {
        result(true)
        return
      }
    }
    result(false)
  }

  private func saveCredentials(
    _ creds: [[String: Any]], passkeys: [[String: Any]], completion: @escaping (Error?) -> Void
  ) {
    if let data = try? JSONSerialization.data(withJSONObject: creds, options: []) {
      LisoAutoFillKeychain.write(data, account: LisoAutoFillKeychain.credentialsAccount)
    }
    if let pkData = try? JSONSerialization.data(withJSONObject: passkeys, options: []) {
      LisoAutoFillKeychain.write(pkData, account: LisoAutoFillKeychain.passkeysAccount)
    }
    guard #available(macOS 11.0, *) else {
      completion(nil)
      return
    }
    // Skipped while Liso is not the enabled provider, then redone on `isEnabled`.
    LisoAutoFillIdentities.rebuild(completion: completion)
  }

  private func clearCredentials(completion: @escaping () -> Void) {
    LisoAutoFillKeychain.delete(account: LisoAutoFillKeychain.credentialsAccount)
    LisoAutoFillKeychain.delete(account: LisoAutoFillKeychain.passkeysAccount)
    guard #available(macOS 11.0, *) else {
      completion()
      return
    }
    LisoAutoFillIdentities.removeAll(completion: completion)
  }
}
