#include "flutter_window.h"

#include <optional>
#include <wincred.h>

#include "flutter/method_channel.h"
#include "flutter/standard_method_codec.h"
#include "flutter/generated_plugin_registrant.h"

namespace {
constexpr wchar_t kCredential[] = L"Paper Shuffle/Session";

void RegisterSessionChannel(flutter::BinaryMessenger* messenger) {
  using flutter::EncodableValue;
  flutter::MethodChannel<EncodableValue> channel(
      messenger, "paper_shuffle/session",
      &flutter::StandardMethodCodec::GetInstance());
  channel.SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() == "read") {
      PCREDENTIALW entry = nullptr;
      if (CredReadW(kCredential, CRED_TYPE_GENERIC, 0, &entry)) {
        std::string token(reinterpret_cast<char*>(entry->CredentialBlob),
                          entry->CredentialBlobSize);
        CredFree(entry);
        result->Success(EncodableValue(token));
      } else if (GetLastError() == ERROR_NOT_FOUND) {
        result->Success();
      } else {
        result->Error("credential", "Cannot read the session credential.");
      }
    } else if (call.method_name() == "write") {
      const auto* token = std::get_if<std::string>(call.arguments());
      if (!token || token->empty()) {
        result->Error("credential", "Missing session token.");
        return;
      }
      CREDENTIALW entry{};
      entry.Type = CRED_TYPE_GENERIC;
      entry.TargetName = const_cast<LPWSTR>(kCredential);
      entry.Persist = CRED_PERSIST_LOCAL_MACHINE;
      entry.CredentialBlobSize = static_cast<DWORD>(token->size());
      entry.CredentialBlob = reinterpret_cast<LPBYTE>(
          const_cast<char*>(token->data()));
      if (CredWriteW(&entry, 0)) {
        result->Success();
      } else {
        result->Error("credential", "Cannot save the session credential.");
      }
    } else if (call.method_name() == "delete") {
      if (CredDeleteW(kCredential, CRED_TYPE_GENERIC, 0) ||
          GetLastError() == ERROR_NOT_FOUND) {
        result->Success();
      } else {
        result->Error("credential", "Cannot remove the session credential.");
      }
    } else {
      result->NotImplemented();
    }
  });
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterSessionChannel(flutter_controller_->engine()->messenger());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
