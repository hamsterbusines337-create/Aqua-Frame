#include "defaults.h"

#include "include/internal/cef_string.h"

#include <windows.h>

namespace aqua {
namespace {
constexpr wchar_t policy_path[] = L"SOFTWARE\\Policies\\AquaFrame";
constexpr wchar_t extensions_policy[] = L"ExtensionSettings";
constexpr wchar_t default_extensions[] = LR"json({"dhdgffkkebhmkfjojejmpbldmpobfkfo":{"installation_mode":"normal_installed","update_url":"https://clients2.google.com/service/update2/crx"}})json";
}

void ConfigureDefaultExtensions(cef_settings_t& settings) {
    CefString(&settings.chrome_policy_id) = policy_path;

    HKEY key = nullptr;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, policy_path, 0, nullptr, 0,
                       KEY_QUERY_VALUE | KEY_SET_VALUE, nullptr, &key, nullptr) != ERROR_SUCCESS) {
        OutputDebugStringW(L"Aqua Frame: could not open the per-user extension policy.\n");
        return;
    }

    // Retain an existing Aqua Frame policy supplied by the user or administrator.
    if (RegQueryValueExW(key, extensions_policy, nullptr, nullptr, nullptr, nullptr) == ERROR_FILE_NOT_FOUND &&
        RegSetValueExW(key, extensions_policy, 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(default_extensions),
                       sizeof(default_extensions)) != ERROR_SUCCESS) {
        OutputDebugStringW(L"Aqua Frame: could not provision the default extension.\n");
    }
    RegCloseKey(key);
}
}
