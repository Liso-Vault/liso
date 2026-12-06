// SPDX-License-Identifier: AGPL-3.0-only
//
// Windows Hello KeyCredentials for Liso's Windows Hello unlock (SPEC §4.7). The key pair lives
// in the Microsoft Passport key storage provider (the TPM where one exists) and signs only after
// Windows Hello verifies the user. Liso derives the key that opens its biometric KEK from the
// signature, so nothing that opens the vault is stored readable in Credential Manager.
//
// Every WinRT call blocks, so it runs on a worker thread in the multithreaded apartment; the
// result comes back to the platform thread through a message posted to the top-level window,
// because Flutter method results must be answered there.
#include "include/liso_windows_hello/liso_windows_hello_plugin.h"

#include <windows.h>
#include <ncrypt.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include <winrt/base.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Security.Credentials.h>
#include <winrt/Windows.Security.Cryptography.h>
#include <winrt/Windows.Storage.Streams.h>

#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {

namespace wf = winrt::Windows::Foundation;
namespace wsc = winrt::Windows::Security::Credentials;
namespace wscr = winrt::Windows::Security::Cryptography;

using flutter::EncodableMap;
using flutter::EncodableValue;

// What a worker computed: a value or an error code for the Dart side.
struct Outcome {
  bool ok = false;
  EncodableValue value;
  std::string code;
  std::string message;

  static Outcome Value(EncodableValue v) {
    Outcome o;
    o.ok = true;
    o.value = std::move(v);
    return o;
  }
  static Outcome Error(std::string code, std::string message) {
    Outcome o;
    o.code = std::move(code);
    o.message = std::move(message);
    return o;
  }
};

std::wstring Widen(const std::string &s) {
  if (s.empty()) return std::wstring();
  const int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring w(static_cast<size_t>(n), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
  return w;
}

std::string StatusCode(wsc::KeyCredentialStatus status) {
  switch (status) {
    case wsc::KeyCredentialStatus::UserCanceled:
    case wsc::KeyCredentialStatus::UserPrefersPassword:
      return "cancelled";
    case wsc::KeyCredentialStatus::NotFound:
      return "not_found";
    case wsc::KeyCredentialStatus::SecurityDeviceLocked:
      return "locked";
    default:
      return "error";
  }
}

std::string StatusMessage(const char *step, wsc::KeyCredentialStatus status) {
  return std::string(step) + " status " + std::to_string(static_cast<int>(status));
}

// A TPM is present when the Microsoft Platform Crypto Provider opens.
bool HasTpm() {
  NCRYPT_PROV_HANDLE provider = 0;
  if (NCryptOpenStorageProvider(&provider, MS_PLATFORM_CRYPTO_PROVIDER, 0) != ERROR_SUCCESS) {
    return false;
  }
  NCryptFreeObject(provider);
  return true;
}

// A desktop app's Windows Hello dialog can open behind its window: bring it to the front once
// it appears (up to 5 s), then let the caller wait for the answer.
template <typename Operation>
void RaisePrompt(const Operation &op) {
  for (int i = 0; i < 100 && op.Status() == wf::AsyncStatus::Started; ++i) {
    HWND dialog = FindWindowW(L"Credential Dialog Xaml Host", nullptr);
    if (dialog != nullptr) {
      SetForegroundWindow(dialog);
      return;
    }
    Sleep(50);
  }
}

Outcome IsAvailable() {
  try {
    if (!wsc::KeyCredentialManager::IsSupportedAsync().get()) {
      return Outcome::Value(EncodableValue(false));
    }
    return Outcome::Value(EncodableValue(HasTpm()));
  } catch (const winrt::hresult_error &) {
    return Outcome::Value(EncodableValue(false));
  }
}

Outcome Create(const std::wstring &name) {
  try {
    auto op = wsc::KeyCredentialManager::RequestCreateAsync(
        name, wsc::KeyCredentialCreationOption::ReplaceExisting);
    RaisePrompt(op);
    const auto result = op.get();
    if (result.Status() != wsc::KeyCredentialStatus::Success) {
      return Outcome::Error(StatusCode(result.Status()), StatusMessage("create", result.Status()));
    }
    return Outcome::Value(EncodableValue());
  } catch (const winrt::hresult_error &e) {
    return Outcome::Error("error", winrt::to_string(e.message()));
  }
}

Outcome Sign(const std::wstring &name, const std::vector<uint8_t> &data) {
  try {
    const auto opened = wsc::KeyCredentialManager::OpenAsync(name).get();
    if (opened.Status() != wsc::KeyCredentialStatus::Success) {
      return Outcome::Error(StatusCode(opened.Status()), StatusMessage("open", opened.Status()));
    }
    const auto buffer = wscr::CryptographicBuffer::CreateFromByteArray(
        winrt::array_view<const uint8_t>(data.data(), static_cast<uint32_t>(data.size())));
    auto op = opened.Credential().RequestSignAsync(buffer);
    RaisePrompt(op);
    const auto result = op.get();
    if (result.Status() != wsc::KeyCredentialStatus::Success) {
      return Outcome::Error(StatusCode(result.Status()), StatusMessage("sign", result.Status()));
    }
    winrt::com_array<uint8_t> signature;
    wscr::CryptographicBuffer::CopyToByteArray(result.Result(), signature);
    return Outcome::Value(EncodableValue(std::vector<uint8_t>(signature.begin(), signature.end())));
  } catch (const winrt::hresult_error &e) {
    return Outcome::Error("error", winrt::to_string(e.message()));
  }
}

Outcome Delete(const std::wstring &name) {
  try {
    wsc::KeyCredentialManager::DeleteAsync(name).get();
  } catch (const winrt::hresult_error &) {
    // missing already
  }
  return Outcome::Value(EncodableValue());
}

// Completions waiting for the platform thread. Shared with the workers, so a worker that
// finishes after the plugin is gone finds it closed instead of freed.
struct Completions {
  UINT message = 0;
  std::mutex mutex;
  std::deque<std::function<void()>> pending;
  bool closed = false;

  void Post(HWND window, std::function<void()> completion) {
    {
      std::lock_guard<std::mutex> lock(mutex);
      if (closed) return;
      pending.push_back(std::move(completion));
    }
    PostMessageW(window, message, 0, 0);
  }

  void Drain() {
    std::deque<std::function<void()>> run;
    {
      std::lock_guard<std::mutex> lock(mutex);
      run.swap(pending);
    }
    for (auto &completion : run) completion();
  }

  void Close() {
    std::lock_guard<std::mutex> lock(mutex);
    closed = true;
    pending.clear();
  }
};

class LisoWindowsHelloPlugin : public flutter::Plugin {
 public:
  static void RegisterWithRegistrar(flutter::PluginRegistrarWindows *registrar) {
    auto plugin = std::make_unique<LisoWindowsHelloPlugin>(registrar);
    auto channel = std::make_unique<flutter::MethodChannel<EncodableValue>>(
        registrar->messenger(), "liso/windows_hello",
        &flutter::StandardMethodCodec::GetInstance());
    channel->SetMethodCallHandler(
        [p = plugin.get()](const flutter::MethodCall<EncodableValue> &call,
                           std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
          p->Handle(call, std::move(result));
        });
    plugin->channel_ = std::move(channel);
    registrar->AddPlugin(std::move(plugin));
  }

  explicit LisoWindowsHelloPlugin(flutter::PluginRegistrarWindows *registrar)
      : registrar_(registrar), completions_(std::make_shared<Completions>()) {
    completions_->message = RegisterWindowMessageW(L"LisoWindowsHelloCompletion");
    delegate_id_ = registrar_->RegisterTopLevelWindowProcDelegate(
        [completions = completions_](HWND, UINT message, WPARAM, LPARAM) -> std::optional<LRESULT> {
          if (message != completions->message) return std::nullopt;
          completions->Drain();
          return 0;
        });
  }

  ~LisoWindowsHelloPlugin() override {
    registrar_->UnregisterTopLevelWindowProcDelegate(delegate_id_);
    completions_->Close();
  }

  LisoWindowsHelloPlugin(const LisoWindowsHelloPlugin &) = delete;
  LisoWindowsHelloPlugin &operator=(const LisoWindowsHelloPlugin &) = delete;

 private:
  void Handle(const flutter::MethodCall<EncodableValue> &call,
              std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
    const auto *args = std::get_if<EncodableMap>(call.arguments());
    const auto get = [args](const char *key) -> const EncodableValue * {
      if (args == nullptr) return nullptr;
      const auto it = args->find(EncodableValue(key));
      return it == args->end() ? nullptr : &it->second;
    };
    const auto *name_value = get("name");
    const auto *name = name_value ? std::get_if<std::string>(name_value) : nullptr;

    const std::string &method = call.method_name();
    std::function<Outcome()> work;
    if (method == "isAvailable") {
      work = IsAvailable;
    } else if (method == "create" || method == "delete" || method == "sign") {
      if (name == nullptr || name->empty()) {
        result->Error("bad_args", "name is required");
        return;
      }
      const std::wstring wide = Widen(*name);
      if (method == "create") {
        work = [wide]() { return Create(wide); };
      } else if (method == "delete") {
        work = [wide]() { return Delete(wide); };
      } else {
        const auto *data_value = get("data");
        const auto *data = data_value ? std::get_if<std::vector<uint8_t>>(data_value) : nullptr;
        if (data == nullptr || data->empty()) {
          result->Error("bad_args", "data is required");
          return;
        }
        work = [wide, bytes = *data]() { return Sign(wide, bytes); };
      }
    } else {
      result->NotImplemented();
      return;
    }

    HWND window = GetAncestor(registrar_->GetView()->GetNativeWindow(), GA_ROOT);
    std::shared_ptr<flutter::MethodResult<EncodableValue>> shared(result.release());
    std::thread([completions = completions_, window, work = std::move(work), shared]() {
      Outcome outcome;
      try {
        winrt::init_apartment(winrt::apartment_type::multi_threaded);
        outcome = work();
        winrt::uninit_apartment();
      } catch (const winrt::hresult_error &e) {
        outcome = Outcome::Error("error", winrt::to_string(e.message()));
      } catch (...) {
        outcome = Outcome::Error("error", "unexpected failure");
      }
      completions->Post(window, [shared, outcome]() {
        if (outcome.ok) {
          shared->Success(outcome.value);
        } else {
          shared->Error(outcome.code, outcome.message);
        }
      });
    }).detach();
  }

  flutter::PluginRegistrarWindows *registrar_;
  std::shared_ptr<Completions> completions_;
  int delegate_id_ = 0;
  std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel_;
};

}  // namespace

void LisoWindowsHelloPluginRegisterWithRegistrar(FlutterDesktopPluginRegistrarRef registrar) {
  LisoWindowsHelloPlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar));
}
