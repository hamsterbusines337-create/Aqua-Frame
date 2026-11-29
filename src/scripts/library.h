#pragma once

#include <filesystem>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

namespace aqua {
inline constexpr size_t script_size_limit = 16 * 1024 * 1024;
struct ScriptProgram;

struct Script {
    std::string id;
    std::string name;
    std::string origin;
    std::shared_ptr<const ScriptProgram> program;
    const std::string& Source() const;
    bool enabled = true;
};

std::string WebOrigin(std::string_view url);
std::vector<Script> SelectScripts(const std::vector<Script>& scripts, std::string_view url);
bool IsJavaScriptFilename(std::wstring_view name);

enum class ScriptImportError { none, capacity, file, size, encoding, metadata, grants, dependencies, execution_time, storage };
const wchar_t* ScriptImportErrorText(ScriptImportError error);

class ScriptLibrary {
public:
    const std::vector<Script>& Items() const { return items_; }
    void Load(const std::filesystem::path& profile);
    ScriptImportError PrepareFile(const std::filesystem::path& path, std::string origin, Script& item) const;
    ScriptImportError PrepareSource(std::wstring_view name, std::string source, std::string origin, Script& item) const;
    bool Save(std::vector<Script> next);

private:
    std::filesystem::path profile_;
    std::vector<Script> items_;
};
}
