import SwiftUI
import ServiceManagement

/// All 8 settings panes rendered inside SettingsView's detail area.
struct SettingsPages: View {
    @ObservedObject var preferences: Preferences
    let page: SettingsPage
    let sample: () -> Void
    @StateObject private var login = LoginItem()
    @State private var apiHelp = false
    @State private var screenAccess = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            switch page {
            case .general: general
            case .capture: capture
            case .pin: pins
            case .ocr: ocr
            case .measure: measure
            case .keys: shortcuts
            case .privacy: privacy
            case .about: about
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .pickerStyle(.menu)
        .font(.system(size: 13))
    }

    // MARK: - General

    private var general: some View {
        VStack(alignment: .leading, spacing: 13) {
            SettingsCard(title: L10n.Settings.sectionStartup) {
                SettingsRow(title: L10n.Settings.launchAtLogin) {
                    HStack(spacing: 8) {
                        if login.status == .requiresApproval {
                            Button(L10n.Settings.approveLoginItem) {
                                SMAppService.openSystemSettingsLoginItems()
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                        }
                        Toggle("", isOn: Binding(get: { login.enabled }, set: { login.change($0) }))
                            .labelsHidden()
                    }
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.hideDock) {
                    Toggle("", isOn: $preferences.options.hideDock)
                        .labelsHidden()
                        .disabled(preferences.options.hideStatus)
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.hideStatus) {
                    Toggle("", isOn: $preferences.options.hideStatus)
                        .labelsHidden()
                        .disabled(preferences.options.hideDock)
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.permissionGuide,
                            subtitle: L10n.Settings.permissionGuideSub) {
                    Toggle("", isOn: $preferences.options.showGuide)
                        .labelsHidden()
                }
            }

            SettingsCard(title: L10n.Settings.sectionAppearance) {
                SettingsRow(title: L10n.Settings.language) {
                    Picker("", selection: $preferences.options.language) {
                        Text(L10n.Settings.languageSystem).tag(DisplayLanguage.system)
                        Text("简体中文").tag(DisplayLanguage.chinese)
                        Text("English").tag(DisplayLanguage.english)
                    }
                    .labelsHidden()
                    .frame(width: 138)
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.appearance) {
                    Picker("", selection: $preferences.options.theme) {
                        Text(L10n.Settings.appearanceSystem).tag(Theme.automatic)
                        Text(L10n.Settings.appearanceLight).tag(Theme.light)
                        Text(L10n.Settings.appearanceDark).tag(Theme.dark)
                    }
                    .labelsHidden()
                    .frame(width: 138)
                }
            }

            SettingsCard(title: L10n.Settings.sectionAutomation) {
                SettingsRow(title: L10n.Settings.allowExternal, subtitle: "snaplet://capture") {
                    HStack(spacing: 8) {
                        GlassToolbarButton(width: 24, height: 24, cornerRadius: 12,
                                           tooltip: L10n.Settings.externalInfoTip) {
                            apiHelp = true
                        } label: {
                            Image(systemName: "questionmark")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .popover(isPresented: $apiHelp) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("snaplet://capture")
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .textSelection(.enabled)
                                Text(L10n.Settings.externalInfoBody)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(14)
                            .frame(width: 280)
                        }
                        Toggle("", isOn: $preferences.options.allowExternalCapture)
                            .labelsHidden()
                    }
                }
            }
        }
        .onAppear { login.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login.refresh()
        }
        .alert(L10n.Settings.loginItemTitle, isPresented: Binding(
            get: { login.error != nil }, set: { if !$0 { login.error = nil } }
        )) {
            Button(L10n.App.ok) { login.error = nil }
        } message: { Text(login.error ?? "") }
    }

    // MARK: - Capture

    private var capture: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L10n.Settings.sectionPermission) {
                SettingsRow(
                    title: L10n.Settings.permissionStatus,
                    subtitle: screenAccess ? L10n.Settings.permissionReadySub : L10n.Settings.permissionMissingSub
                ) {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Image(systemName: screenAccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                            Text(screenAccess ? L10n.Settings.permissionAllowed : L10n.Settings.permissionMissing)
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(screenAccess ? Color.green : Color.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background((screenAccess ? Color.green : Color.orange).opacity(0.14), in: Capsule())

                        GlassToolbarButton(width: 26, height: 26, cornerRadius: 7,
                                           tooltip: L10n.Settings.recheckPermission) {
                            screenAccess = CGPreflightScreenCaptureAccess()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .medium))
                        }

                        GlassToolbarButton(accentHover: true, width: 26, height: 26, cornerRadius: 7,
                                           tooltip: L10n.Settings.openSystemSettingsTip) {
                            Capture.openSettings()
                        } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 12, weight: .medium))
                        }
                    }
                }
            }

            SettingsCard(title: L10n.Settings.sectionSelection) {
                SettingsRow(title: L10n.Settings.detectWindows,
                            subtitle: L10n.Settings.detectWindowsSub) {
                    Toggle("", isOn: $preferences.options.windowSelection)
                        .labelsHidden()
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.showCursor) {
                    Toggle("", isOn: $preferences.options.includeCursor)
                        .labelsHidden()
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.dimming) {
                    HStack(spacing: 10) {
                        Slider(value: Binding(
                            get: { Double(preferences.options.dimming) },
                            set: { preferences.options.dimming = Int($0.rounded()) }
                        ), in: 10...85)
                        .frame(width: 140)
                        Text("\(preferences.options.dimming)%")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                }
            }
        }
        .onAppear { screenAccess = CGPreflightScreenCaptureAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenAccess = CGPreflightScreenCaptureAccess()
        }
    }

    // MARK: - Pins

    private var pins: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L10n.Settings.sectionPinAppearance) {
                SettingsRow(title: L10n.Settings.pinShadow) {
                    Toggle("", isOn: $preferences.options.pinShadow)
                        .labelsHidden()
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.pinOpacity) {
                    Picker("", selection: $preferences.options.pinOpacity) {
                        ForEach([100, 85, 70, 50, 30], id: \.self) { value in
                            Text("\(value)%").tag(value)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 96)
                }
            }

            SettingsCard(title: L10n.Settings.sectionPinInteraction) {
                SettingsRow(title: L10n.Settings.pinHoverBar) {
                    Toggle("", isOn: $preferences.options.pinHeader)
                        .labelsHidden()
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.pinScrollZoom,
                            subtitle: L10n.Settings.pinScrollZoomSub) {
                    Toggle("", isOn: $preferences.options.scrollZoom)
                        .labelsHidden()
                }
            }
        }
    }

    // MARK: - OCR

    private var ocr: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L10n.Settings.sectionOCR) {
                SettingsRow(title: L10n.Settings.ocrLanguage) {
                    Picker("", selection: $preferences.options.text.language) {
                        Text(L10n.Settings.ocrSimplified).tag(TextLanguage.simplified)
                        Text(L10n.Settings.ocrTraditional).tag(TextLanguage.traditional)
                        Text("English").tag(TextLanguage.english)
                    }
                    .labelsHidden()
                    .frame(width: 176)
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.ocrKeepLines) {
                    Toggle("", isOn: $preferences.options.text.keepLines)
                        .labelsHidden()
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.ocrCorrectWords) {
                    Toggle("", isOn: $preferences.options.text.correctWords)
                        .labelsHidden()
                }
            }
        }
    }

    // MARK: - Measure

    private var measure: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L10n.Settings.sectionMeasure) {
                SettingsRow(title: L10n.Settings.showDimensions) {
                    Toggle("", isOn: $preferences.options.showSize)
                        .labelsHidden()
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.showCoordinates) {
                    Toggle("", isOn: $preferences.options.showPosition)
                        .labelsHidden()
                }
                SettingsDivider()
                SettingsRow(title: L10n.Settings.measureUnits,
                            subtitle: L10n.Settings.measureUnitsSub) {
                    Picker("", selection: $preferences.options.usePoints) {
                        Text(L10n.Settings.unitPixels).tag(false)
                        Text(L10n.Settings.unitPoints).tag(true)
                    }
                    .labelsHidden()
                    .frame(width: 126)
                }
            }
        }
    }

    // MARK: - Shortcuts

    private var shortcuts: some View {
        let dark = colorScheme == .dark
        return VStack(alignment: .leading, spacing: 14) {
            SettingsCard {
                ForEach(Command.allCases, id: \.rawValue) { command in
                    if command != .capture { SettingsDivider() }
                    HStack(spacing: 10) {
                        Image(systemName: command.symbol)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Color.accentInk)
                            .frame(width: 24, height: 24)
                            .background(Color.accentInk.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(command.title)
                                .font(.system(size: 13, weight: .medium))
                            Text(command.global ? L10n.Settings.scopeGlobal : L10n.Settings.scopeLocal)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        let recording = preferences.recording == command
                        Button {
                            preferences.warning = nil
                            preferences.recording = command
                        } label: {
                            Text(recording
                                 ? L10n.Settings.pressKeys
                                 : (preferences.shortcuts[command]?.label ?? L10n.Settings.unassigned))
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .frame(minWidth: 88, minHeight: 26)
                                .padding(.horizontal, 8)
                                .foregroundStyle(recording ? Color.snapBlue : .primary)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(recording
                                              ? Color.snapBlue.opacity(dark ? 0.22 : 0.12)
                                              : (dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055)))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(recording ? Color.snapBlue : (dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)),
                                                      lineWidth: recording ? 1.5 : 0.5)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        GlassToolbarButton(width: 26, height: 26, cornerRadius: 7, tooltip: L10n.Settings.clearShortcut) {
                            preferences.assign(nil, to: command)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .semibold))
                        }

                        GlassToolbarButton(width: 26, height: 26, cornerRadius: 7,
                                           tooltip: L10n.Settings.resetShortcut(command.standard.label)) {
                            preferences.assign(command.standard, to: command)
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 11, weight: .medium))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: preferences.warning == nil ? "keyboard" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(preferences.warning == nil ? Color.secondary : Color.orange)
                Text(preferences.warning ?? L10n.Settings.shortcutGuide)
                    .font(.system(size: 11.5))
                    .foregroundStyle(preferences.warning == nil ? Color.secondary : Color.orange)
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Privacy

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L10n.Settings.sectionPrivacy) {
                ForEach(PrivacyKind.allCases, id: \.self) { kind in
                    if kind != .phone { SettingsDivider() }
                    HStack(spacing: 10) {
                        Image(systemName: kind.symbol)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(Color.accentInk)
                            .frame(width: 24, height: 24)
                            .background(Color.accentInk.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        Text(kind.title)
                            .font(.system(size: 13))
                        Spacer()
                        Toggle(kind.title, isOn: Binding(
                            get: { preferences.enabled.contains(kind) },
                            set: { _ in preferences.toggle(kind) }
                        ))
                        .labelsHidden()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                }
            }

            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.accentInk)
                    .padding(.top, 1)
                Text(L10n.Settings.privacyNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - About

    private var about: some View {
        let dark = colorScheme == .dark
        return VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 88, height: 88)
                .shadow(color: Color.snapBlue.opacity(0.28), radius: 16, y: 6)

            VStack(spacing: 5) {
                HStack(spacing: 8) {
                    Text("Snaplet")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text("v\(version)")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06), in: Capsule())
                    }
                }
                Text(L10n.App.tagline)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.accentInk)
                Text(L10n.Settings.localBadge)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045), in: Capsule())

            Button(action: sample) {
                Label(L10n.Settings.trySample, systemImage: "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(height: 32)
                    .background(Color.snapBlue, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
    }
}
