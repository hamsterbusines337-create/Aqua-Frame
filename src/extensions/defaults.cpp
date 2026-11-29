#include "defaults.h"

#include "include/cef_parser.h"

#include <string>
#include <string_view>

#include <windows.h>

namespace aqua {
namespace {
constexpr wchar_t policy_path[] = L"SOFTWARE\\Policies\\AquaFrame";
constexpr wchar_t extensions_policy[] = L"ExtensionSettings";
constexpr auto tampermonkey_id = "dhdgffkkebhmkfjojejmpbldmpobfkfo";

bool AddDefaultExtension(HKEY key) {
    DWORD size = 0;
    const auto result = RegGetValueW(key, nullptr, extensions_policy, RRF_RT_REG_SZ,
                                     nullptr, nullptr, &size);
    auto policy = CefDictionaryValue::Create();
    if (result == ERROR_SUCCESS) {
        if (size < sizeof(wchar_t) || size > 64 * 1024 || size % sizeof(wchar_t)) return false;
        std::wstring raw(size / sizeof(wchar_t), L'\0');
        if (RegGetValueW(key, nullptr, extensions_policy, RRF_RT_REG_SZ,
                         nullptr, raw.data(), &size) != ERROR_SUCCESS) return false;
        auto value = CefParseJSON(raw.c_str(), JSON_PARSER_RFC);
        if (!value || value->GetType() != VTYPE_DICTIONARY) return false;
        policy = value->GetDictionary()->Copy(false);
        if (auto wildcard = policy->GetDictionary("*")) {
            const auto mode = wildcard->GetString("installation_mode");
            if (mode == "blocked" || mode == "removed") return true;
        }
        CefDictionaryValue::KeyList keys;
        policy->GetKeys(keys);
        for (const auto& name : keys) {
            // Chromium allows a comma-separated list of IDs in one policy key.
            const auto text = name.ToString();
            std::string_view ids(text);
            for (size_t pos = 0; pos < ids.size();) {
                const auto end = ids.find(',', pos);
                if (ids.substr(pos, end == std::string_view::npos ? end : end - pos) == tampermonkey_id)
                    return true;
                if (end == std::string_view::npos) break;
                pos = end + 1;
            }
        }
    } else if (result != ERROR_FILE_NOT_FOUND) {
        return false;
    }

    auto extension = CefDictionaryValue::Create();
    extension->SetString("installation_mode", "normal_installed");
    extension->SetString("update_url", "https://clients2.google.com/service/update2/crx");
    policy->SetDictionary(tampermonkey_id, extension);
    auto value = CefValue::Create();
    value->SetDictionary(policy);
    const auto json = CefWriteJSON(value, JSON_WRITER_DEFAULT).ToWString();
    if (json.empty()) return false;
    return RegSetValueExW(key, extensions_policy, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(json.c_str()),
        static_cast<DWORD>((json.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
}
}

void ConfigureDefaultExtensions(cef_settings_t& settings) {
    CefString(&settings.chrome_policy_id) = policy_path;

    HKEY key = nullptr;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, policy_path, 0, nullptr, 0,
                       KEY_QUERY_VALUE | KEY_SET_VALUE, nullptr, &key, nullptr) != ERROR_SUCCESS) {
        OutputDebugStringW(L"Aqua Frame: could not open the per-user extension policy.\n");
        return;
    }

    if (!AddDefaultExtension(key))
        OutputDebugStringW(L"Aqua Frame: could not provision the default extension.\n");
    RegCloseKey(key);
}
}
