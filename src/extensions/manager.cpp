#include "manager.h"
#include "../scripts/library.h"
#include "include/cef_drag_data.h"

#include "include/cef_frame.h"
#include "include/cef_image.h"
#include "include/cef_request_context.h"
#include "include/views/cef_box_layout.h"
#include "include/views/cef_browser_view.h"
#include "include/views/cef_browser_view_delegate.h"
#include "include/views/cef_button_delegate.h"
#include "include/views/cef_fill_layout.h"
#include "include/views/cef_label_button.h"
#include "include/views/cef_window.h"
#include "include/views/cef_window_delegate.h"

#include <algorithm>
#include <dwmapi.h>

namespace aqua {
namespace {
constexpr auto extensions_url = "chrome://extensions/";
constexpr cef_color_t aqua_toolbar = 0xff14243a;
constexpr cef_color_t aqua_background = 0xff0b1628;
constexpr cef_color_t aqua_accent = 0xff7dd3fc;
constexpr WORD mark_resource_id = 101;

CefRefPtr<CefImage> LoadAquaMark() {
    const auto module = GetModuleHandleW(L"AquaFrame.dll");
    if (!module) return nullptr;
    const auto resource = FindResourceW(module, MAKEINTRESOURCEW(mark_resource_id), RT_RCDATA);
    if (!resource) return nullptr;
    const auto loaded = LoadResource(module, resource);
    const auto size = SizeofResource(module, resource);
    const auto bytes = loaded ? LockResource(loaded) : nullptr;
    if (!bytes || !size) return nullptr;

    auto image = CefImage::CreateImage();
    if (!image->AddPNG(1.0f, bytes, size)) return nullptr;
    return image;
}

class ManagerBrowserView final : public CefBrowserViewDelegate {
public:
    cef_runtime_style_t GetBrowserRuntimeStyle() override {
        return CEF_RUNTIME_STYLE_CHROME;
    }

private:
    IMPLEMENT_REFCOUNTING(ManagerBrowserView);
};

class InstallHelp final : public CefButtonDelegate {
public:
    void OnThemeChanged(CefRefPtr<CefView> view) override {
        view->SetBackgroundColor(aqua_toolbar);
    }

    void OnButtonPressed(CefRefPtr<CefButton> button) override {
        auto window = button->GetWindow();
        if (!window) return;
        MessageBoxW(window->GetWindowHandle(),
            L"Включите режим разработчика и перетащите ZIP или CRX из Проводника на страницу.\n\n"
            L"Для ZIP файл manifest.json должен лежать в корне архива.\n\n"
            L"Для .js и .user.js откройте Aqua Scripts по кнопке рядом.",
            L"Установка расширений — Aqua Frame", MB_OK | MB_ICONINFORMATION);
    }

private:
    IMPLEMENT_REFCOUNTING(InstallHelp);
};

class OpenScripts final : public CefButtonDelegate {
public:
    explicit OpenScripts(std::function<void()> callback) : callback_(std::move(callback)) {}
    void OnThemeChanged(CefRefPtr<CefView> view) override { view->SetBackgroundColor(aqua_toolbar); }
    void OnButtonPressed(CefRefPtr<CefButton>) override { callback_(); }
private:
    std::function<void()> callback_;
    IMPLEMENT_REFCOUNTING(OpenScripts);
};

class OpenTampermonkey final : public CefButtonDelegate {
public:
    explicit OpenTampermonkey(CefRefPtr<CefBrowserView> view) : view_(view) {}
    void OnThemeChanged(CefRefPtr<CefView> view) override { view->SetBackgroundColor(aqua_toolbar); }
    void OnButtonPressed(CefRefPtr<CefButton>) override {
        auto browser = view_->GetBrowser();
        if (!browser) return;
        auto frame = browser->GetMainFrame();
        if (!frame || !frame->GetURL().ToString().starts_with(extensions_url)) return;
        frame->ExecuteJavaScript(R"JS((async () => {
            if (location.protocol !== 'chrome:' || location.hostname !== 'extensions') return;
            const id = 'dhdgffkkebhmkfjojejmpbldmpobfkfo';
            const openDetails = async () => {
                const list = await chrome.developerPrivate.getExtensionsInfo({
                    includeDisabled: true, includeTerminated: true
                });
                if (!list.some(extension => extension.id === id)) return false;
                location.assign('/?id=' + id);
                return true;
            };
            try {
                if (await openDetails()) return;
                await chrome.developerPrivate.autoUpdate();
                if (await openDetails()) return;
                alert('Tampermonkey пока не появился. Проверьте доступ к Chrome Web Store и нажмите Tampermonkey ещё раз.');
            } catch {
                alert('Chromium не смог проверить установку Tampermonkey. Закройте окно расширений и откройте его снова.');
            }
        })();)JS", extensions_url, 0);
    }
private:
    CefRefPtr<CefBrowserView> view_;
    IMPLEMENT_REFCOUNTING(OpenTampermonkey);
};

class ManagerWindow final : public CefWindowDelegate {
public:
    ManagerWindow(CefRefPtr<CefBrowserView> view, std::function<void()> open_scripts)
        : view_(view), open_scripts_(std::move(open_scripts)) {}

    cef_runtime_style_t GetWindowRuntimeStyle() override {
        return CEF_RUNTIME_STYLE_CHROME;
    }

    void OnWindowCreated(CefRefPtr<CefWindow> window) override {
        window->SetTitle(L"Расширения — Aqua Frame");
        if (auto mark = LoadAquaMark()) {
            window->SetWindowIcon(mark);
            window->SetWindowAppIcon(mark);
        }
        window->SetBackgroundColor(aqua_background);
        const BOOL dark = TRUE;
        DwmSetWindowAttribute(window->GetWindowHandle(), 20, &dark, sizeof(dark));

        CefBoxLayoutSettings settings;
        settings.horizontal = false;
        auto layout = window->SetToBoxLayout(settings);

        auto toolbar = CefPanel::CreatePanel(nullptr);
        toolbar->SetBackgroundColor(aqua_toolbar);
        CefBoxLayoutSettings row;
        row.horizontal = true;
        row.inside_border_horizontal_spacing = 8;
        row.between_child_spacing = 8;
        toolbar->SetToBoxLayout(row);
        auto help = CefLabelButton::CreateLabelButton(new InstallHelp, L"Как перетащить файл");
        help->SetMinimumSize(CefSize(0, 42));
        help->SetEnabledTextColors(aqua_accent);
        help->SetBackgroundColor(aqua_toolbar);
        help->SetFontList("Segoe UI, 13px");
        help->SetHorizontalAlignment(CEF_HORIZONTAL_ALIGNMENT_LEFT);
        toolbar->AddChildView(help);
        auto scripts = CefLabelButton::CreateLabelButton(new OpenScripts(open_scripts_), L"Aqua Scripts · импорт и перетаскивание JS");
        scripts->SetMinimumSize(CefSize(0, 42));
        scripts->SetEnabledTextColors(aqua_accent);
        scripts->SetBackgroundColor(aqua_toolbar);
        scripts->SetFontList("Segoe UI, 13px");
        toolbar->AddChildView(scripts);

        auto tampermonkey = CefLabelButton::CreateLabelButton(new OpenTampermonkey(view_), L"Tampermonkey");
        tampermonkey->SetMinimumSize(CefSize(0, 42));
        tampermonkey->SetEnabledTextColors(aqua_accent);
        tampermonkey->SetBackgroundColor(aqua_toolbar);
        tampermonkey->SetFontList("Segoe UI, 13px");
        toolbar->AddChildView(tampermonkey);

        window->AddChildView(toolbar);
        window->AddChildView(view_);
        layout->SetFlexForView(view_, 1);
        window->CenterWindow(CefSize(900, 660));
        window->Show();
        view_->RequestFocus();
    }

    bool CanClose(CefRefPtr<CefWindow>) override {
        const auto browser = view_->GetBrowser();
        return !browser || browser->GetHost()->TryCloseBrowser();
    }

    void OnWindowDestroyed(CefRefPtr<CefWindow>) override { view_ = nullptr; }

private:
    CefRefPtr<CefBrowserView> view_;
    std::function<void()> open_scripts_;

    IMPLEMENT_REFCOUNTING(ManagerWindow);
};

bool IsManagerPage(const std::string& url) {
    return url == "chrome://extensions" || url.starts_with(extensions_url);
}
}

ExtensionManager::ExtensionManager(HWND owner, std::function<void(std::wstring)> open_web_tab,
                                   std::function<void()> open_scripts)
    : owner_(owner), open_web_tab_(std::move(open_web_tab)), open_scripts_(std::move(open_scripts)) {}

bool ExtensionManager::Open() {
    if (closing_) return false;
    if (opening_) return true;

    for (const auto& browser : browsers_) {
        if (browser->GetHost()->IsReadyToBeClosed()) continue;

        auto view = CefBrowserView::GetForBrowser(browser);
        auto window = view ? view->GetWindow() : nullptr;
        if (window && !window->IsClosed()) {
            if (window->IsMinimized()) window->Restore();
            window->Activate();
            view->RequestFocus();
            return true;
        }
    }

    auto context = CefRequestContext::GetGlobalContext();
    const bool first_window = browsers_.empty();
    if (first_window) {
        previous_theme_ = context->GetChromeColorSchemeMode();
        previous_color_ = context->GetChromeColorSchemeColor();
        context->SetChromeColorScheme(CEF_COLOR_VARIANT_DARK, previous_color_);
    }

    CefBrowserSettings settings;
    settings.background_color = aqua_background;
    auto view = CefBrowserView::CreateBrowserView(this, extensions_url, settings,
                                                  nullptr, context, new ManagerBrowserView);
    opening_ = true;
    if (view && CefWindow::CreateTopLevelWindow(new ManagerWindow(view, open_scripts_))) return true;

    opening_ = false;
    if (first_window) context->SetChromeColorScheme(previous_theme_, previous_color_);
    return false;
}

bool ExtensionManager::HasBrowsers() const {
    return opening_ || !browsers_.empty();
}

void ExtensionManager::Close() {
    if (closing_) return;
    closing_ = true;
    const auto browsers = browsers_;
    for (const auto& browser : browsers) {
        if (browser->IsValid()) browser->GetHost()->CloseBrowser(true);
    }
}

void ExtensionManager::OnAfterCreated(CefRefPtr<CefBrowser> browser) {
    opening_ = false;
    browsers_.push_back(browser);
    if (closing_) browser->GetHost()->CloseBrowser(true);
}

void ExtensionManager::OnBeforeClose(CefRefPtr<CefBrowser> browser) {
    const auto id = browser->GetIdentifier();
    std::erase_if(browsers_, [id](const auto& item) {
        return item->GetIdentifier() == id;
    });
    if (HasBrowsers()) return;
    browser->GetHost()->GetRequestContext()->SetChromeColorScheme(previous_theme_, previous_color_);
    if (closing_) PostMessageW(owner_, WM_CLOSE, 0, 0);
}

bool ExtensionManager::OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                                      CefRefPtr<CefRequest> request, bool user_gesture, bool) {
    const auto url = request->GetURL();
    if (!frame->IsMain() || IsManagerPage(url.ToString())) return false;
    OpenExternalLink(url, user_gesture);
    return true;
}

bool ExtensionManager::OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int,
    const CefString& target, const CefString&, CefLifeSpanHandler::WindowOpenDisposition, bool user_gesture,
    const CefPopupFeatures&, CefWindowInfo&, CefRefPtr<CefClient>&, CefBrowserSettings&,
    CefRefPtr<CefDictionaryValue>&, bool*) {
    OpenExternalLink(target, user_gesture);
    return true;
}

void ExtensionManager::OpenExternalLink(const CefString& target, bool user_gesture) {
    const auto url = target.ToWString();
    if (!closing_ && user_gesture && (url.starts_with(L"https://") || url.starts_with(L"http://"))) {
        open_web_tab_(url);
        SetForegroundWindow(owner_);
    }
}

bool ExtensionManager::OnDragEnter(CefRefPtr<CefBrowser>, CefRefPtr<CefDragData> data, DragOperationsMask) {
    std::vector<CefString> paths;
    if (!data->GetFilePaths(paths)) data->GetFileNames(paths);
    return std::ranges::any_of(paths, [](const CefString& path) {
        return IsJavaScriptFilename(path.ToWString());
    });
}
}
