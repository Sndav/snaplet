import Foundation

/// Centralized, Apple HIG-aligned Chinese & English UX copy catalog.
/// Keep labels concise, title-cased in English for actions/menus, and consistent across surfaces.
enum L10n {
    // MARK: - App & Menus
    enum App {
        static var name: String { localized("Snaplet 拾屏", "Snaplet") }
        static var tagline: String { localized("随手一截，随处可贴。", "Capture once. Pin anywhere.") }
        static var statusTooltip: String { localized("Snaplet · 左键截图，右键菜单", "Snaplet · Click to capture, right-click for menu") }
        static var statusRecordingTooltip: String { localized("Snaplet 正在录屏 · 左键停止，右键控制", "Snaplet Recording · Click to stop, right-click for controls") }
        static var statusPausedTooltip: String { localized("Snaplet 已暂停录屏 · 左键停止，右键控制", "Snaplet Recording Paused · Click to stop, right-click for controls") }
        static var settingsTitle: String { localized("Snaplet 设置", "Snaplet Settings") }
        static var openImage: String { localized("打开图片…", "Open Image…") }
        static var settingsMenu: String { localized("设置…", "Settings…") }
        static var quit: String { localized("退出 Snaplet", "Quit Snaplet") }
        static func closeAllPins(_ count: Int) -> String {
            localized("关闭全部贴图（\(count)）", "Close All Pins (\(count))")
        }
        static var editMenu: String { localized("编辑", "Edit") }
        static var undo: String { localized("撤销", "Undo") }
        static var redo: String { localized("重做", "Redo") }
        static var cut: String { localized("剪切", "Cut") }
        static var copy: String { localized("复制", "Copy") }
        static var paste: String { localized("粘贴", "Paste") }
        static var selectAll: String { localized("全选", "Select All") }
        static var close: String { localized("关闭", "Close") }
        static var ok: String { localized("好", "OK") }
        static var later: String { localized("稍后", "Later") }
        static var openSystemSettings: String { localized("前往系统设置", "Open System Settings") }
        static var clickToCaptureTip: String { localized("点击菜单栏取景框截图", "Click the menu bar icon to capture") }
        static func shortcutCaptureTip(_ key: String) -> String { localized("\(key) 截图", "\(key) to capture") }
        static var rightClickSettingsSuffix: String { localized(" · 右键打开设置", " · Right-click for settings") }
        static var permissionAlertTitle: String { localized("需要屏幕录制权限", "Screen Recording Permission Required") }
        static var permissionAlertBody: String {
            localized("请在「系统设置 → 隐私与安全性 → 屏幕与系统录音」中勾选 Snaplet，并按提示重启应用。打开本地图片与剪贴板贴图无需此权限。",
                      "Enable Snaplet in System Settings → Privacy & Security → Screen & System Audio Recording, then relaunch. Local files and clipboard pins do not require this permission.")
        }
        static func captureFailed(_ reason: String) -> String {
            localized("截图失败 · \(reason)", "Capture failed · \(reason)")
        }
    }

    // MARK: - Commands & Tools
    enum Command {
        static var capture: String { localized("开始截图", "Capture") }
        static var record: String { localized("录制视频", "Record Video") }
        static var pin: String { localized("贴到桌面", "Pin to Screen") }
        static var scanScreen: String { localized("全屏扫二维码", "Scan Screen QR") }
        static var redact: String { localized("一键打码", "Smart Redact") }
        static var ocr: String { localized("文字识别", "Extract Text") }
    }

    enum Tool {
        static var rectangle: String { localized("矩形", "Rectangle") }
        static var ellipse: String { localized("椭圆", "Ellipse") }
        static var arrow: String { localized("箭头", "Arrow") }
        static var pen: String { localized("画笔", "Pen") }
        static var text: String { localized("文字", "Text") }
        static var mosaic: String { localized("马赛克", "Mosaic") }
        static var mask: String { localized("实色遮挡", "Solid Mask") }
    }

    // MARK: - Editor Toolbar & Style Bar
    enum Editor {
        static var undo: String { localized("撤销", "Undo") }
        static var redo: String { localized("重做", "Redo") }
        static var undoTip: String { localized("撤销  ⌘Z", "Undo  ⌘Z") }
        static var redoTip: String { localized("重做  ⇧⌘Z", "Redo  ⇧⌘Z") }
        static var scanQR: String { localized("识别二维码", "Scan QR") }
        static var recordSelection: String { localized("录制该区域", "Record Region") }
        static var save: String { localized("保存", "Save") }
        static var saveTip: String { localized("保存 PNG  ⌘S", "Save PNG  ⌘S") }
        static var copy: String { localized("复制", "Copy") }
        static var copyTip: String { localized("复制（保留编辑）  ⌘C", "Copy & Keep Editing  ⌘C") }
        static var close: String { localized("退出", "Close") }
        static var closeTip: String { localized("退出  Esc", "Close  Esc") }
        static var done: String { localized("完成", "Done") }
        static var doneTip: String { localized("复制并完成  ↩", "Copy & Done  ↩") }
        static var divider: String { localized("分隔线", "Divider") }
        static var stroke: String { localized("仅描边", "Stroke") }
        static var fill: String { localized("实心填充", "Fill") }
        static var customColor: String { localized("自定义颜色", "Custom Color") }
        static var fontSize: String { localized("字号", "Font Size") }
        static var boxMosaic: String { localized("矩形马赛克", "Box Mosaic") }
        static var brushMosaic: String { localized("画笔马赛克", "Brush Mosaic") }
        static var smartRedactTip: String { localized("一键打码  ⇧⌘M", "Smart Redact  ⇧⌘M") }
        static var maskHint: String { localized("拖框遮挡 · 拖边调整 · 点击自动块移除", "Drag to mask · Drag edge to resize · Click auto-mask to remove") }
        static func strokeWidth(_ px: Int) -> String { localized("线宽 \(px) px", "Width \(px) px") }
        static func fontSizePx(_ px: Int) -> String { localized("字号 \(px) px", "Font \(px) px") }
        static func mosaicBlock(_ px: Int) -> String { localized("马赛克颗粒 \(px) px", "Block \(px) px") }
        static func mosaicBrush(_ px: Int) -> String { localized("画笔大小 \(px) px", "Brush \(px) px") }
        static var qrContent: String { localized("二维码内容", "QR Content") }
        static var webLink: String { localized("网页链接", "Web Link") }
        static var openLink: String { localized("在浏览器中打开", "Open in Browser") }
        static var copyContentTip: String { localized("复制内容  ⌘C", "Copy  ⌘C") }
        static var binaryQRUnavailable: String { localized("暂不支持显示此二维码的二进制数据。", "Binary QR data cannot be displayed.") }
        static var cancelTip: String { localized("取消  Esc", "Cancel  Esc") }
    }

    // MARK: - HUD Feedback & Toast
    enum Status {
        static var copied: String { localized("已复制", "Copied") }
        static var saved: String { localized("已保存", "Saved") }
        static var pinned: String { localized("已贴到桌面", "Pinned") }
        static var recognizing: String { localized("正在识别…", "Recognizing…") }
        static var recognitionFailed: String { localized("识别失败，请重试", "Recognition failed") }
        static var saveFailed: String { localized("保存失败，请检查目录权限与磁盘空间", "Save failed. Check folder permissions and disk space.") }
        static var clipboardCopyFailed: String { localized("无法写入剪贴板", "Could not write to clipboard") }
        static var openLinkFailed: String { localized("无法打开此链接", "Could not open link") }
        static var emptyClipboard: String { localized("剪贴板暂无图片", "No image in clipboard") }
        static var noSensitiveMatches: String { localized("未检测到敏感信息，请复核或手动遮挡", "No sensitive info detected") }
        static func redactedCount(_ count: Int) -> String {
            localized("已遮挡 \(count) 处 · 分享前请复核", "Redacted \(count) · Review before sharing")
        }
        static func redactedWatermark(_ count: Int, copies: Int) -> String {
            count == 0
                ? localized("已遮挡 \(copies) 处水印 · 分享前请复核", "Redacted \(copies) watermark copies · Review before sharing")
                : localized("已遮挡 \(count) 处敏感信息、\(copies) 处水印 · 分享前请复核",
                            "Redacted \(count) and \(copies) watermark copies · Review before sharing")
        }
        static var noTextFound: String { localized("未识别到文字", "No text detected") }
        static var noQRFound: String { localized("未检测到二维码，可重新框选或按 Esc 退出", "No QR code detected. Select again or press Esc.") }
        static func multipleQRsFound(_ count: Int) -> String {
            localized("检测到 \(count) 个二维码，点击高亮框查看", "Found \(count) QR codes. Click one to view.")
        }
    }

    // MARK: - Pin Floating Window
    enum Pin {
        static var alwaysOnTop: String { localized("始终置顶", "Always on Top") }
        static var actualSize: String { localized("恢复原始大小", "Actual Size") }
        static var moreActions: String { localized("更多操作", "More Actions") }
        static var closeTip: String { localized("关闭贴图  Esc", "Close Pin  Esc") }
        static var close: String { localized("关闭贴图", "Close Pin") }
        static var opacity: String { localized("不透明度", "Opacity") }
        static var annotate: String { localized("再次标注", "Annotate Again") }
        static var copy: String { localized("复制图片", "Copy Image") }
        static var save: String { localized("保存为 PNG…", "Save as PNG…") }
    }

    // MARK: - Screen Recording
    enum Record {
        static var selectHint: String { localized("拖动框选录屏区域，或单击窗口 · 按 Esc 退出", "Drag to select recording region or click a window · Esc to cancel") }
        static var start: String { localized("开始录制", "Record") }
        static var startTip: String { localized("开始录制  ↩", "Start Recording  ↩") }
        static var stop: String { localized("停止录制", "Stop Recording") }
        static func stopTip(_ key: String?) -> String {
            if let key { return localized("停止并保存  \(key)", "Stop & Save  \(key)") }
            return localized("停止并保存", "Stop & Save")
        }
        static var pause: String { localized("暂停录制", "Pause") }
        static var resume: String { localized("继续录制", "Resume") }
        static var discard: String { localized("取消录制", "Discard Recording") }
        static var discardTip: String { localized("取消并丢弃录制", "Discard Recording") }
        static var pausedBadge: String { localized("已暂停", "Paused") }
        static var audioOnTip: String { localized("系统声音：开启", "System Audio: On") }
        static var audioOffTip: String { localized("系统声音：关闭", "System Audio: Off") }
        static var cursorOnTip: String { localized("鼠标指针：显示", "Mouse Pointer: Shown") }
        static var cursorOffTip: String { localized("鼠标指针：隐藏", "Mouse Pointer: Hidden") }
        static func fpsTip(_ fps: Int) -> String { localized("帧率：\(fps) fps（点击切换）", "Frame Rate: \(fps) fps (Click to toggle)") }
        static func countdownTip(_ seconds: Int) -> String {
            seconds > 0
                ? localized("倒计时：\(seconds) 秒（点击关闭）", "Countdown: \(seconds)s (Click to turn off)")
                : localized("倒计时：无（点击设为 3 秒）", "Countdown: Off (Click for 3s)")
        }
        static var alreadyRecording: String { localized("正在录屏中，请先停止当前录制", "Recording in progress. Stop it first.") }
        static var discarded: String { localized("已取消录制", "Recording discarded") }
        static var tooShort: String { localized("录制时间过短，未生成视频", "Recording too short; no video saved") }
        static var savedVideo: String { localized("视频已保存", "Video saved") }
        static var copiedVideo: String { localized("已复制视频文件", "Video file copied") }
        static var trashedVideo: String { localized("已移到废纸篓", "Moved to Trash") }
        static func failed(_ reason: String) -> String { localized("录屏失败 · \(reason)", "Recording failed · \(reason)") }
        static var previewTitle: String { localized("录屏已完成", "Recording Saved") }
        static var revealInFinder: String { localized("在访达中显示", "Show in Finder") }
        static var copyFile: String { localized("复制视频", "Copy Video") }
        static var copyFileTip: String { localized("复制视频文件  ⌘C", "Copy Video File  ⌘C") }
        static var saveAs: String { localized("另存为…", "Save As…") }
        static var saveAsTip: String { localized("另存为 MP4  ⌘S", "Save As MP4  ⌘S") }
        static var moveToTrash: String { localized("移到废纸篓", "Move to Trash") }
        static var playPause: String { localized("播放 / 暂停", "Play / Pause") }
        static var muteToggle: String { localized("静音 / 取消静音", "Mute / Unmute") }
        static var closePreview: String { localized("关闭预览  Esc", "Close Preview  Esc") }
        static var chooseFolder: String { localized("选择录屏保存文件夹", "Choose Recording Save Folder") }
        static var areaTooSmall: String { localized("录屏区域过小，请至少框选 16 × 16 pt", "Selection too small (minimum 16 × 16 pt)") }
    }

    // MARK: - Long Screenshot
    enum Scroll {
        static var action: String { localized("长截图", "Long Screenshot") }
        static var actionTip: String { localized("长截图（手动滚动，自动拼接）", "Long Screenshot (scroll to stitch)") }
        static var hint: String { localized("滚动页面，自动拼接", "Scroll to extend the image") }
        static var lost: String { localized("滚得太快了，往回滚一点", "Too fast. Scroll back a little") }
        static var finish: String { localized("完成长截图", "Finish Long Screenshot") }
        static var finishTip: String { localized("完成并打开编辑", "Finish & Edit") }
        static var cancel: String { localized("取消长截图", "Cancel Long Screenshot") }
        static var areaTooSmall: String { localized("长截图区域过小，请至少框选 80 × 80 pt", "Selection too small (minimum 80 × 80 pt)") }
        static func full(_ height: Int) -> String {
            localized("已达到长度上限（\(height) px），自动完成", "Reached the length limit (\(height) px)")
        }
    }

    // MARK: - Live Photo
    enum Live {
        static var action: String { localized("LIVE 图", "Live Photo") }
        static var actionTip: String { localized("LIVE 图（当前画面 + 接下来 3 秒动态）", "Live Photo (this image + the next 3 seconds)") }
        static var capturing: String { localized("正在拍摄 LIVE 图", "Capturing Live Photo") }
        static var finishing: String { localized("正在生成 LIVE 图", "Finishing Live Photo") }
        static var previewTitle: String { localized("LIVE 图已生成", "Live Photo Ready") }
        static var previewNote: String { localized("点击画面播放 · 保存前请检查动态部分", "Click to play · Review the motion before saving") }
        static var addToPhotos: String { localized("存入“照片”", "Add to Photos") }
        static var saveFiles: String { localized("保存到文件夹…", "Save to Folder…") }
        static var saveNote: String {
            localized("LIVE 图由同名的 JPG 和 MOV 组成，导入“照片”时请同时选中两个文件。",
                      "A Live Photo is a JPG and a MOV with the same name. Select both when importing into Photos.")
        }
        static var discardTip: String { localized("关闭且不保存  Esc", "Close Without Saving  Esc") }
        static var addedToPhotos: String { localized("已存入“照片”", "Added to Photos") }
        static var photosDenied: String {
            localized("请在系统设置 → 隐私与安全性 → 照片中允许 Snaplet 添加照片",
                      "Allow Snaplet to add photos in System Settings → Privacy & Security → Photos")
        }
        static func addFailed(_ reason: String) -> String { localized("存入“照片”失败 · \(reason)", "Could not add to Photos · \(reason)") }
    }

    // MARK: - Settings
    enum Settings {
        static var pageGeneral: String { localized("通用", "General") }
        static var pageCapture: String { localized("截图", "Capture") }
        static var pageToolbar: String { localized("工具条", "Toolbar") }
        static var pageRecord: String { localized("录屏", "Record") }
        static var pagePin: String { localized("贴图", "Pins") }
        static var pageOCR: String { "OCR" }
        static var pageMeasure: String { localized("测量", "Measure") }
        static var pageKeys: String { localized("快捷键", "Shortcuts") }
        static var pagePrivacy: String { localized("隐私", "Privacy") }
        static var pageAbout: String { localized("关于", "About") }

        static var sectionStartup: String { localized("启动与图标", "Startup & Icons") }
        static var launchAtLogin: String { localized("开机自启动", "Launch at Login") }
        static var approveLoginItem: String { localized("批准登录项", "Approve") }
        static var hideDock: String { localized("隐藏 Dock 图标", "Hide Dock Icon") }
        static var hideStatus: String { localized("隐藏菜单栏图标", "Hide Menu Bar Icon") }
        static var permissionGuide: String { localized("权限缺失提醒", "Permission Reminder") }
        static var permissionGuideSub: String { localized("未开启录屏权限时显示快捷引导", "Show a brief tip when screen access is missing") }

        static var sectionAppearance: String { localized("外观与语言", "Appearance & Language") }
        static var language: String { localized("界面语言", "Language") }
        static var languageSystem: String { localized("跟随系统", "System") }
        static var appearance: String { localized("外观主题", "Appearance") }
        static var appearanceSystem: String { localized("跟随系统", "System") }
        static var appearanceLight: String { localized("浅色", "Light") }
        static var appearanceDark: String { localized("深色", "Dark") }

        static var sectionAutomation: String { localized("外部调用", "Automation") }
        static var allowExternal: String { localized("允许外部应用调用", "Allow External Capture") }
        static var externalInfoTip: String { localized("查看调用说明", "Usage Info") }
        static var externalInfoBody: String {
            localized("启用后，其他应用可通过此地址唤起交互式框选。仅接受该固定地址，不支持参数，不会自动保存或回传图片。",
                      "Other apps can open the interactive capture overlay using this exact URL. No arguments, automatic export, or image return.")
        }

        static var sectionPermission: String { localized("屏幕录制权限", "Screen Recording Permission") }
        static var permissionStatus: String { localized("授权状态", "Permission Status") }
        static var permissionReadySub: String { localized("已就绪，可正常截取屏幕与窗口", "Ready to capture displays and windows") }
        static var permissionMissingSub: String { localized("请在系统设置中开启 Snaplet 并重启应用", "Enable Snaplet in System Settings and relaunch") }
        static var permissionAllowed: String { localized("已授权", "Allowed") }
        static var permissionMissing: String { localized("未生效", "Not Active") }
        static var recheckPermission: String { localized("重新检测", "Check Again") }
        static var openSystemSettingsTip: String { localized("打开系统设置", "Open System Settings") }

        static var sectionSelection: String { localized("框选体验", "Selection") }
        static var detectWindows: String { localized("悬停识别窗口", "Highlight Windows on Hover") }
        static var detectWindowsSub: String { localized("单击即可直接选中当前窗口", "Click once to capture the hovered window") }
        static var showCursor: String { localized("包含鼠标指针", "Include Mouse Pointer") }
        static var dimming: String { localized("选区外压暗", "Backdrop Dimming") }

        static var sectionToolbarShown: String { localized("显示在工具条", "In the Toolbar") }
        static var sectionToolbarHidden: String { localized("已隐藏", "Hidden") }
        static var toolbarHiddenHint: String { localized("把不需要的按钮拖到这里", "Drag buttons here to hide them") }
        static var toolbarNote: String {
            localized("拖动调整顺序，点击可隐藏或放回。隐藏后仍可使用快捷键或右键菜单。长截图、LIVE 图和录制只在截取屏幕时出现。",
                      "Drag to rearrange. Click to hide or restore. Hidden features keep their shortcuts or context menu. Long Screenshot, Live Photo and Record appear only when capturing the screen.")
        }
        static var toolbarReset: String { localized("恢复默认", "Restore Defaults") }
        static var toolbarShownValue: String { localized("已显示", "Shown") }
        static var toolbarHiddenValue: String { localized("已隐藏", "Hidden") }
        static var toolbarMoveLeft: String { localized("前移", "Move Left") }
        static var toolbarMoveRight: String { localized("后移", "Move Right") }

        static var sectionRecordQuality: String { localized("视频质量", "Video Quality") }
        static var recordFPS: String { localized("录制帧率", "Frame Rate") }
        static var recordCodec: String { localized("视频编码", "Video Codec") }
        static var recordCodecH264: String { localized("H.264（通用兼容）", "H.264 (Compatible)") }
        static var recordCodecHEVC: String { localized("HEVC（体积更小）", "HEVC (Smaller Files)") }
        static var sectionRecordCapture: String { localized("画面与声音", "Capture & Audio") }
        static var recordCursor: String { localized("显示鼠标指针", "Show Mouse Pointer") }
        static var recordClicks: String { localized("高亮鼠标点击", "Highlight Mouse Clicks") }
        static var recordAudio: String { localized("录制系统声音", "Capture System Audio") }
        static var recordAudioSub: String { localized("采集桌面与正在播放的应用音频", "Records desktop and app audio") }
        static var recordCountdown: String { localized("开始前倒计时", "Start Countdown") }
        static var recordCountdownNone: String { localized("无", "None") }
        static var recordCountdownThree: String { localized("3 秒", "3 Seconds") }
        static var sectionRecordOutput: String { localized("输出与保存", "Output & Saving") }
        static var recordFolder: String { localized("默认保存位置", "Save Location") }
        static var recordChangeFolder: String { localized("更改…", "Change…") }
        static var recordOpenFolder: String { localized("打开目录", "Open Folder") }
        static var recordFinishAction: String { localized("停止录制后", "After Recording") }
        static var recordFinishPreview: String { localized("保存并显示预览卡片", "Save & Show Preview Card") }
        static var recordFinishReveal: String { localized("保存并在访达中显示", "Save & Reveal in Finder") }
        static var recordFinishAsk: String { localized("每次询问保存位置", "Ask Where to Save") }

        static var sectionPinAppearance: String { localized("贴图外观", "Pin Appearance") }
        static var pinShadow: String { localized("窗口阴影", "Window Shadow") }
        static var pinOpacity: String { localized("默认不透明度", "Default Opacity") }
        static var sectionPinInteraction: String { localized("交互方式", "Interaction") }
        static var pinHoverBar: String { localized("悬停显示悬浮栏", "Show Floating Bar on Hover") }
        static var pinScrollZoom: String { localized("滚轮缩放贴图", "Scroll to Zoom") }
        static var pinScrollZoomSub: String { localized("双击恢复原始大小 · Esc 关闭焦点贴图", "Double-click for actual size · Esc to close focused pin") }

        static var sectionOCR: String { localized("本机文字识别", "On-Device OCR") }
        static var ocrLanguage: String { localized("识别语言", "Recognition Language") }
        static var ocrSimplified: String { localized("简体中文与英文", "Simplified Chinese + EN") }
        static var ocrTraditional: String { localized("繁体中文与英文", "Traditional Chinese + EN") }
        static var ocrKeepLines: String { localized("保留换行", "Preserve Line Breaks") }
        static var ocrCorrectWords: String { localized("启用语言纠错", "Language Correction") }

        static var sectionMeasure: String { localized("选区标尺", "Selection Readout") }
        static var showDimensions: String { localized("显示选区尺寸", "Show Dimensions") }
        static var showCoordinates: String { localized("显示选区坐标", "Show Origin Coordinates") }
        static var measureUnits: String { localized("测量单位", "Units") }
        static var measureUnitsSub: String { localized("仅影响标尺显示，导出始终为原图像素", "Display only; exports always use source pixels") }
        static var unitPixels: String { localized("像素 (px)", "Pixels (px)") }
        static var unitPoints: String { localized("屏幕点 (pt)", "Points (pt)") }

        static var scopeGlobal: String { localized("全局", "Global") }
        static var scopeLocal: String { localized("选区与贴图", "Editor & Pins") }
        static var pressKeys: String { localized("请按组合键…", "Press Keys…") }
        static var unassigned: String { localized("未设置", "None") }
        static var clearShortcut: String { localized("清除快捷键", "Clear Shortcut") }
        static func resetShortcut(_ key: String) -> String { localized("恢复默认 \(key)", "Reset to \(key)") }
        static var shortcutGuide: String {
            localized("点击按键框后按下 F1–F12（可单独使用），或 ⌘、⌥、⌃ 搭配字母或数字，按 Esc 取消。若 F 键触发的是亮度、音量等功能，请同时按住 fn。",
                      "Click a key box and press F1–F12, alone or with modifiers, or ⌘, ⌥, or ⌃ with a letter or number. Press Esc to cancel. If F keys control brightness or volume, hold fn.")
        }

        static var sectionPrivacy: String { localized("一键打码检测类型", "Smart Redact Detection") }
        static var sectionRedactStyle: String { localized("遮挡方式", "Redaction Style") }
        static var redactStyle: String { localized("一键打码使用", "Smart Redact Uses") }
        static var redactMosaic: String { localized("马赛克", "Mosaic") }
        static var redactSolid: String { localized("实色块", "Solid Block") }
        static var redactMosaicSub: String { localized("加入随机噪点，颗粒随文字大小自动调整", "Adds random noise. The block size follows the text.") }
        static var redactSolidSub: String { localized("完全不透明，不留下任何原图颜色", "Fully opaque. Keeps no color of the original.") }
        static var privacyNote: String {
            localized("识别全程由本机 Vision 引擎完成，不上传任何图像。分享前请复核遮挡区域。",
                      "All detection runs locally via Apple Vision with zero uploads. Always review before sharing.")
        }

        static var localBadge: String { localized("全本机处理 · 零网络上传", "100% On-Device · Private") }
        static var trySample: String { localized("试用示例", "Try Sample") }

        static var loginItemTitle: String { localized("登录项", "Login Item") }
        static var dockToggleFailed: String { localized("Dock 图标状态未能切换，已恢复原设置。", "Could not change Dock visibility. Restored previous state.") }
        static var settingsTitleAlert: String { localized("设置", "Settings") }
    }

    // MARK: - Privacy Kinds
    enum Privacy {
        static var phone: String { localized("电话号码", "Phone Number") }
        static var email: String { localized("邮箱地址", "Email Address") }
        static var name: String { localized("姓名", "Name") }
        static var address: String { localized("地址", "Address") }
        static var identity: String { localized("证件与车牌号", "ID, Passport & Plate") }
        static var card: String { localized("银行卡号", "Bank Card Number") }
        static var secret: String { localized("密码、密钥与验证码", "Passwords, Keys & Codes") }
        static var ip: String { localized("IP 地址", "IP Address") }
        static var qr: String { localized("二维码", "QR Code") }
        static var watermark: String { localized("屏幕水印", "Screen Watermark") }
    }

    // MARK: - Errors & Shortcut Warnings
    enum Errors {
        static var missingDisplay: String { localized("显示器已断开，请重新截图。", "Display disconnected. Please try again.") }
        static var recordMissingDisplay: String { localized("未找到目标显示器，无法开始录屏。", "Target display unavailable for recording.") }
        static var recordStartFailed: String { localized("无法初始化视频编码器，请重试。", "Could not initialize video encoder. Try again.") }
        static var recordFinishFailed: String { localized("视频写入失败，请检查磁盘空间与目录权限。", "Could not finish writing video. Check disk space and folder permissions.") }
        static var captureDenied: String { localized("请在系统设置中允许 Snaplet 录制屏幕。", "Allow Snaplet to capture the screen in System Settings.") }
        static var imageTooLarge: String { localized("图片尺寸超限（单边不超过 16384 px，总像素不超过 4000 万）。", "Image exceeds limits (max 16,384 px per side, 40 MP total).") }
        static var imageUnreadable: String { localized("无法读取图片，请检查文件格式是否完整。", "Could not read image. Check its format and integrity.") }
        static var invalidCrop: String { localized("选区超出图片范围，请重新框选。", "Selection extends outside the image.") }
        static var allocationFailed: String { localized("内存不足，请缩小图片后重试。", "Insufficient memory. Try a smaller image.") }
        static var encodingFailed: String { localized("PNG 编码失败，请重试。", "Could not encode PNG. Try again.") }
        static var clipboardFailed: String { localized("写入剪贴板失败，请重试。", "Could not write to clipboard. Try again.") }
        static var loginItemFailed: String { localized("无法修改登录项。", "Could not update Login Item. ") }
        static var settingsSaveFailed: String { localized("无法保存设置。", "Could not save settings. ") }
        static var settingsCorrupt: String { localized("设置文件损坏，已恢复默认配置。", "Settings could not be read. Defaults restored.") }
        static var hotKeyUnavailable: String { localized("无法监听全局快捷键，请从菜单栏操作。", "Global shortcuts unavailable. Use the menu bar.") }
        static func hotKeysInUse(_ keys: [String]) -> String {
            localized("\(keys.joined(separator: "、")) 已被其他应用占用，请重新设置。",
                      "Already in use: \(keys.joined(separator: ", ")).")
        }
        static var invalidShortcut: String { localized("请使用 F1–F12，或 ⌘、⌥、⌃ 搭配字母或数字。", "Use F1–F12, or combine ⌘, ⌥, or ⌃ with a letter or number.") }
        static func conflictShortcut(_ key: String) -> String { localized("\(key) 与现有快捷键冲突，已保留原设置。", "\(key) conflicts with an existing shortcut.") }
        static func registerShortcutFailed(_ key: String) -> String { localized("\(key) 注册失败，可能已被系统占用。", "Could not register \(key). It may be reserved by macOS.") }
        static var unregisterShortcutFailed: String { localized("无法解除旧快捷键，请重启 Snaplet。", "Could not unregister previous shortcut. Restart Snaplet.") }
    }
}
