import Foundation
import WebKit
import AppKit
import UniformTypeIdentifiers

@MainActor
public final class StoryKitBridge: NSObject, WKScriptMessageHandler, ObservableObject {
    public weak var webView: WKWebView?
    
    public override init() {
        super.init()
    }

    private static func mappedLang(from locale: String) -> String {
        switch locale {
        case "zh-CN", "zh-Hans", "zh":
            return "zh"
        case "ja", "ja-JP":
            return "ja"
        default:
            return "en"
        }
    }

    private static func configuredPreferencesJSON() -> String {
        let defaults = UserDefaults.standard
        var prefsDict: [String: String] = [:]

        if let atlasStyle = defaults.string(forKey: "atlasStyle") {
            prefsDict["atlasStyle"] = atlasStyle
        }
        if let quality = defaults.string(forKey: "quality") {
            prefsDict["quality"] = quality
        }
        if defaults.object(forKey: "dayCycle") != nil {
            prefsDict["dayCycle"] = defaults.bool(forKey: "dayCycle") ? "1" : "0"
        }
        if defaults.object(forKey: "shadowSoftness") != nil {
            let softness = defaults.double(forKey: "shadowSoftness")
            prefsDict["shadowSoftness"] = String(format: "%.1f", softness)
        }
        if let locale = defaults.string(forKey: "locale") {
            prefsDict["lang"] = mappedLang(from: locale)
        }

        guard let jsonData = try? JSONSerialization.data(withJSONObject: prefsDict, options: []),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            return "{}"
        }
        return jsonString
    }

    // MARK: - Injected JavaScript Glue
    public static var userScript: WKUserScript {
        let initialPrefsJSON = configuredPreferencesJSON()
        let scriptSource = """
        (function() {
            if (window.__STORYKIT_INITIALIZED__) return;
            window.__STORYKIT_INITIALIZED__ = true;

            const initialPrefs = \(initialPrefsJSON);
            for (const [key, val] of Object.entries(initialPrefs)) {
                try {
                    localStorage.setItem(key, String(val));
                } catch (e) {}
            }

            function isVisible(el) {
                return Boolean(el && el.offsetParent !== null);
            }

            function clickExportMenuItem(matcher) {
                const findMatch = () => {
                    const items = Array.from(document.querySelectorAll('[role="menuitem"], [role="menuitemcheckbox"], button, [role="button"]'));
                    return items.find((el) => isVisible(el) && matcher(el));
                };

                const existing = findMatch();
                if (existing) {
                    existing.click();
                    return;
                }

                const triggers = Array.from(document.querySelectorAll('footer.panel-foot button[aria-haspopup="menu"]'));
                const exportBtn = triggers.find(isVisible) || triggers[0];
                if (!exportBtn) return;

                exportBtn.click();
                setTimeout(() => {
                    const target = findMatch();
                    if (target) target.click();
                }, 100);
            }

            window.StoryKitNative = {
                isMacNative: true,
                version: "1.1.0",

                saveFile: function(filename, blobOrDataUrl) {
                    if (typeof blobOrDataUrl === 'string') {
                        window.webkit.messageHandlers.storyKit.postMessage({
                            action: "saveFile",
                            filename: filename,
                            data: blobOrDataUrl
                        });
                    } else if (blobOrDataUrl instanceof Blob) {
                        const reader = new FileReader();
                        reader.onload = function() {
                            window.webkit.messageHandlers.storyKit.postMessage({
                                action: "saveFile",
                                filename: filename,
                                data: reader.result
                            });
                        };
                        reader.readAsDataURL(blobOrDataUrl);
                    }
                },

                openProjectJson: function(jsonString) {
                    try {
                        const parsed = JSON.parse(jsonString);
                        const blob = new Blob([jsonString], { type: 'application/json' });
                        const file = new File([blob], 'project.json', { type: 'application/json' });

                        const dispatchFile = () => {
                            const fileInputs = document.querySelectorAll('input[type="file"]');
                            if (fileInputs.length > 0) {
                                const input = fileInputs[0];
                                const dt = new DataTransfer();
                                dt.items.add(file);
                                input.files = dt.files;
                                input.dispatchEvent(new Event('change', { bubbles: true }));
                            } else {
                                window.dispatchEvent(new CustomEvent('storykit:open-project', { detail: { json: jsonString, doc: parsed } }));
                            }
                        };

                        if (document.body?.dataset?.module === 'home') {
                            window.location.hash = '#/world';
                            setTimeout(dispatchFile, 80);
                        } else {
                            dispatchFile();
                        }
                    } catch (e) {
                        console.error("[StoryKit] Failed to parse project JSON:", e);
                    }
                },

                triggerNewWorld: function() {
                    if (document.body?.dataset?.module === 'home') {
                        window.location.hash = '#/world';
                        return;
                    }

                    const dicePairs = Array.from(document.querySelectorAll('.dice-pair'));
                    for (const pair of dicePairs) {
                        if (!isVisible(pair)) continue;
                        const buttons = Array.from(pair.querySelectorAll('button:not([disabled])'));
                        const rollBtn = buttons[buttons.length - 1];
                        if (rollBtn) {
                            rollBtn.click();
                            return;
                        }
                    }

                    const seedInputs = Array.from(document.querySelectorAll('.seed input')).filter(isVisible);
                    if (seedInputs.length > 0) {
                        const input = seedInputs[0];
                        input.value = Math.random().toString(36).substring(2, 9);
                        input.dispatchEvent(new Event('input', { bubbles: true }));
                        input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
                        return;
                    }

                    window.location.hash = '#/world';
                },

                triggerExportProject: function() {
                    clickExportMenuItem((el) => {
                        const text = (el.textContent || '').trim();
                        return text.includes('世界文件') || text.includes('World file') || text.includes('ワールドファイル') || text.includes('生长状态') || text.includes('Growth state');
                    });
                },

                triggerExportMap: function(format) {
                    const fmt = (format || 'png').toUpperCase();
                    clickExportMenuItem((el) => (el.textContent || '').trim().toUpperCase() === fmt);
                },

                syncPreferences: function(prefs) {
                    if (!prefs) return;
                    for (const [key, val] of Object.entries(prefs)) {
                        try {
                            localStorage.setItem(key, String(val));
                        } catch (e) {}
                    }
                }
            };

            // Intercept automatic anchor tag downloads
            const originalCreateElement = document.createElement.bind(document);
            document.createElement = function(tagName, options) {
                const element = originalCreateElement(tagName, options);
                if (tagName && tagName.toLowerCase() === 'a') {
                    const originalClick = element.click.bind(element);
                    element.click = function() {
                        if (element.hasAttribute('download')) {
                            const filename = element.getAttribute('download') || 'download';
                            const href = element.getAttribute('href');
                            if (href) {
                                if (href.startsWith('data:') || href.startsWith('blob:')) {
                                    fetch(href)
                                        .then(res => res.blob())
                                        .then(blob => {
                                            window.StoryKitNative.saveFile(filename, blob);
                                        })
                                        .catch(() => originalClick());
                                    return;
                                }
                            }
                        }
                        originalClick();
                    };
                }
                return element;
            };
        })();
        """

        return WKUserScript(
            source: scriptSource,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
    }

    // MARK: - WKScriptMessageHandler
    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "storyKit",
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else {
            return
        }

        switch action {
        case "saveFile":
            handleSaveFile(payload: body)
        case "openFileDialog":
            handleOpenFileDialog()
        default:
            break
        }
    }

    // MARK: - Save Dialog
    private func handleSaveFile(payload: [String: Any]) {
        guard let filename = payload["filename"] as? String,
              let dataString = payload["data"] as? String else {
            return
        }

        var rawData: Data?
        if dataString.starts(with: "data:") {
            if let commaIndex = dataString.firstIndex(of: ",") {
                let base64Part = String(dataString[dataString.index(after: commaIndex)...])
                rawData = Data(base64Encoded: base64Part, options: .ignoreUnknownCharacters)
            }
        } else {
            rawData = dataString.data(using: .utf8)
        }

        guard let fileData = rawData else { return }

        let savePanel = NSSavePanel()
        savePanel.canCreateDirectories = true
        savePanel.nameFieldStringValue = filename
        savePanel.isExtensionHidden = false

        let ext = (filename as NSString).pathExtension
        if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
            savePanel.allowedContentTypes = [utType]
        }

        // Default export directory if set in user defaults
        if let defaultDir = UserDefaults.standard.string(forKey: "defaultExportDirectory"),
           !defaultDir.isEmpty {
            savePanel.directoryURL = URL(fileURLWithPath: defaultDir)
        }

        guard let window = NSApp.keyWindow ?? NSApp.windows.first else { return }

        savePanel.beginSheetModal(for: window) { response in
            if response == .OK, let targetURL = savePanel.url {
                do {
                    try fileData.write(to: targetURL, options: .atomic)
                } catch {
                    let alert = NSAlert()
                    alert.messageText = NSLocalizedString("storykit.alert.save_error.title", comment: "Save Error")
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    alert.runModal()
                }
            }
        }
    }

    // MARK: - Open Dialog
    public func handleOpenFileDialog() {
        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.allowsMultipleSelection = false
        openPanel.allowedContentTypes = [
            UTType(filenameExtension: "storykit") ?? .json,
            UTType(filenameExtension: "carto") ?? .json,
            .json
        ]

        guard let window = NSApp.keyWindow ?? NSApp.windows.first else { return }

        openPanel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let selectedURL = openPanel.url {
                self?.openProjectFile(at: selectedURL)
            }
        }
    }

    public func openProjectFile(at fileURL: URL) {
        do {
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let escaped = content
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "`", with: "\\`")
                .replacingOccurrences(of: "$", with: "\\$")

            let js = "window.StoryKitNative?.openProjectJson(`\(escaped)`);"
            webView?.evaluateJavaScript(js, completionHandler: nil)
        } catch {
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("storykit.alert.open_error.title", comment: "Open Error")
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    // MARK: - Native Commands
    public func triggerNewWorld() {
        webView?.evaluateJavaScript("window.StoryKitNative?.triggerNewWorld();", completionHandler: nil)
    }

    public func triggerExportProject() {
        webView?.evaluateJavaScript("window.StoryKitNative?.triggerExportProject();", completionHandler: nil)
    }

    public func triggerExportMap(format: String) {
        webView?.evaluateJavaScript("window.StoryKitNative?.triggerExportMap('\(format)');", completionHandler: nil)
    }

    public func triggerDefaultExportMap() {
        let format = UserDefaults.standard.string(forKey: "defaultExportFormat") ?? "png"
        triggerExportMap(format: format)
    }

    public func syncPreferences() {
        let jsonString = Self.configuredPreferencesJSON()
        let js = "window.StoryKitNative?.syncPreferences(\(jsonString));"
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }
}
