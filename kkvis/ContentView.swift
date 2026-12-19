import SwiftUI
#if os(macOS)
import AppKit
#endif

struct ContentView: View {
#if os(macOS)
    @Bindable var model: KeyDisplayModel
    let overlayController: KeyOverlayController
    @State private var stageMaxCharactersText = ""
    @State private var fontCatalog = ContentView.fallbackFontCatalog
    @AppStorage("overlay.keycapsFontSize") private var keycapsFontSize = 20.0
    @AppStorage("overlay.keycapsPadding") private var keycapsPadding = 8.0
    @AppStorage("overlay.groupedFontSize") private var groupedFontSize = 20.0
    @AppStorage("overlay.groupedPadding") private var groupedPadding = 4.0
    @AppStorage("overlay.stageFontSize") private var stageFontSize = 20.0
    @AppStorage("overlay.keycapSpacing") private var keycapSpacing = 6.0
    @AppStorage("overlay.edgeMargin") private var edgeMargin = 36.0
    @AppStorage("overlay.releaseDuration") private var releaseDuration = 0.5
    @AppStorage("overlay.groupDuration") private var groupDuration = 1.5
    @AppStorage("overlay.groupWidthRatioPercent") private var groupWidthRatioPercent = 40.0
    @AppStorage("overlay.stageDuration") private var stageDuration = 2.0
    @AppStorage("overlay.stageMaxCharacters") private var stageMaxCharacters = 12.0
    @AppStorage("overlay.stageMaxCharactersMigrated") private var stageMaxCharactersMigrated = false
    @AppStorage("overlay.stageWidth") private var stageWidth = Double(KeyOverlayLayout.defaultStageWidth)
    @AppStorage("overlay.stageHeight") private var stageHeight = Double(KeyOverlayLayout.defaultStageHeight)
    @AppStorage("overlay.stageIdleHideDuration") private var stageIdleHideDuration = 60.0
    @AppStorage("overlay.position") private var positionRawValue = OverlayPosition.bottomCenter.rawValue
    @AppStorage("overlay.characterMode") private var characterModeRawValue = KeyCharacterMode.uppercase.rawValue
    @AppStorage("overlay.displayStyle") private var displayStyleRawValue = KeyDisplayStyle.keycaps.rawValue
    @AppStorage("overlay.fallbackFontFamily") private var fallbackFontFamily = "PingFang SC"
    @AppStorage("overlay.collapseRepeatedKeys") private var collapseRepeatedKeys = true
    @AppStorage("overlay.keycapPressEffect") private var keycapPressEffect = true
    @AppStorage("overlay.keycapTheme") private var keycapThemeRawValue = KeycapTheme.dark.rawValue
    @AppStorage("overlay.screenTarget") private var screenTargetRawValue = OverlayScreenTarget.followMouse.storageValue
    @AppStorage("overlay.trackpadIndicatorEnabled") private var trackpadIndicatorEnabled = false
    @AppStorage("overlay.trackpadFingerMask") private var trackpadFingerMask = KeyOverlayConfiguration.defaultTrackpadFingerMask
    @AppStorage("overlay.mouseClickIndicatorEnabled") private var mouseClickIndicatorEnabled = false
    @AppStorage("app.interfaceLanguage") private var interfaceLanguageRawValue = InterfaceLanguage.system.rawValue
#endif

    var body: some View {
#if os(macOS)
        settingsView
#else
        Text("按键可视化仅支持 macOS")
            .padding()
#endif
    }

#if os(macOS)
    var overlayConfiguration: KeyOverlayConfiguration {
        KeyOverlayConfiguration(
            position: OverlayPosition(rawValue: positionRawValue) ?? .bottomCenter,
            keycapsFontSize: keycapsFontSize,
            keycapsPadding: keycapsPadding,
            groupedFontSize: groupedFontSize,
            groupedPadding: groupedPadding,
            stageFontSize: stageFontSize,
            keycapSpacing: keycapSpacing,
            edgeMargin: edgeMargin,
            releaseDuration: releaseDuration,
            groupDuration: groupDuration,
            groupWidthRatioPercent: groupWidthRatioPercent,
            stageDuration: stageDuration,
            stageMaxCharacters: Int(stageMaxCharacters),
            stageWidth: CGFloat(stageWidth),
            stageHeight: CGFloat(stageHeight),
            stageIdleHideDuration: stageIdleHideDuration,
            characterMode: KeyCharacterMode(rawValue: characterModeRawValue) ?? .uppercase,
            displayStyle: KeyDisplayStyle(rawValue: displayStyleRawValue) ?? .keycaps,
            fallbackFontFamily: fallbackFontFamily,
            collapseRepeatedKeys: collapseRepeatedKeys,
            keycapPressEffect: keycapPressEffect,
            keycapTheme: KeycapTheme(rawValue: keycapThemeRawValue) ?? .dark,
            screenTarget: OverlayScreenTarget(storageValue: screenTargetRawValue),
            trackpadIndicatorEnabled: trackpadIndicatorEnabled,
            trackpadVisibleFingerCounts: KeyOverlayConfiguration.trackpadFingerCounts(from: trackpadFingerMask),
            mouseClickIndicatorEnabled: mouseClickIndicatorEnabled
        )
    }

    /// 真实字体库的菜单数据（推荐 / 按首字母分组的其它字体）。
    nonisolated static func currentFontCatalog() -> FontFamilyCatalog {
        FontFamilyCatalog(
            installed: KeyOverlayFont.allFamilies(),
            recommended: KeyOverlayFont.fallbackFamilies,
            builtIn: KeyOverlayFont.builtInFamilies
        )
    }

    /// 字体枚举不成功时的兜底（至少保留"推荐字体"），避免菜单整个空掉。
    static var fallbackFontCatalog: FontFamilyCatalog {
        FontFamilyCatalog(
            installed: KeyOverlayFont.fallbackFamilies,
            recommended: KeyOverlayFont.fallbackFamilies,
            builtIn: KeyOverlayFont.builtInFamilies
        )
    }

    var fontFamilyPicker: some View {
        Menu {
            Text("推荐字体")
            ForEach(fontCatalog.recommended, id: \.self) { family in
                fontItem(family)
            }
            if !fontCatalog.otherSections.isEmpty {
                Divider()
                Text("其它字体")
                ForEach(fontCatalog.otherSections, id: \.key) { section in
                    Menu(section.key) {
                        ForEach(section.families, id: \.self) { family in
                            fontItem(family)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(fallbackFontFamily)
                if !fontCatalog.isInstalled(fallbackFontFamily) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .help(Text("字体已失效"))
                }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
    }

    private func fontItem(_ family: String) -> some View {
        Button {
            fallbackFontFamily = family
        } label: {
            if family == fallbackFontFamily {
                Label(family, systemImage: "checkmark")
            } else {
                Text(family)
            }
        }
    }

    fileprivate var interfaceLanguage: InterfaceLanguage {
        InterfaceLanguage(rawValue: interfaceLanguageRawValue) ?? .system
    }

    var settingsView: some View {
        settingsContent
            .frame(minWidth: 620, idealWidth: 680, minHeight: 640, idealHeight: 820)
            .background(Color(nsColor: .windowBackgroundColor))
            .preferredColorScheme(.dark)
            .environment(\.locale, interfaceLanguage.locale)
            .modifier(FontFamilyCatalogModifier(catalog: $fontCatalog))
            .modifier(SettingsLifecycleModifier(view: self))
    }

    var settingsContent: some View {
        TabView {
            settingsTab {
                header
                statusSection
                displayStyleSection
                trackpadSettingsSection
                mouseSettingsSection
                if displayStyleRawValue == KeyDisplayStyle.grouped.rawValue {
                    groupedSettingsSection
                }
                if displayStyleRawValue == KeyDisplayStyle.stage.rawValue {
                    stageSettingsSection
                }
                if displayStyleRawValue == KeyDisplayStyle.keycaps.rawValue {
                    keycapsSettingsSection
                }
                positionSection
            }
            .tabItem {
                Label("显示", systemImage: "keyboard")
            }

            settingsTab {
                languageSection
                appearanceSection
                characterModeSection
            }
            .tabItem {
                Label("外观", systemImage: "paintpalette")
            }

            settingsTab {
                aboutSection
            }
            .tabItem {
                Label("关于", systemImage: "info.circle")
            }
        }
    }

    func settingsTab<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22, content: content)
                .padding(26)
        }
    }

    func pushOverlayUpdate() {
        overlayController.scheduleUpdate(
            keys: model.displayedKeys,
            groups: model.groups,
            pressedKeyCodes: model.pressedKeyCodes,
            stageHasFilled: model.stageHasFilled,
            stageIsHidden: model.stageIsHidden,
            trackpadTouchCount: model.trackpadTouchCount,
            touchBubble: model.touchBubble,
            mouseClickState: model.mouseClickState,
            mouseBubble: model.mouseBubble,
            configuration: overlayConfiguration
        )
    }

    func syncModelWithConfiguration() {
        model.setReleaseDuration(overlayConfiguration.releaseDuration)
        model.setGroupDuration(overlayConfiguration.groupDuration)
        model.setGroupWidthRatioPercent(overlayConfiguration.groupWidthRatioPercent)
        model.setCollapseRepeatedKeys(overlayConfiguration.collapseRepeatedKeys)
        model.setScreenTarget(overlayConfiguration.screenTarget)
        model.setStageDuration(overlayConfiguration.stageDuration)
        model.setStageIdleHideDuration(overlayConfiguration.stageIdleHideDuration)
        model.setStageMaxCharacters(overlayConfiguration.stageMaxCharacters)
        model.setStageWidth(overlayConfiguration.stageWidth)
        model.setCharacterMode(overlayConfiguration.characterMode)
        model.setStageFont(
            size: overlayConfiguration.stageFontSize,
            fallbackFontFamily: overlayConfiguration.fallbackFontFamily
        )
        model.setGroupedFont(
            size: overlayConfiguration.groupedFontSize,
            fallbackFontFamily: overlayConfiguration.fallbackFontFamily
        )
        model.setTrackpadVisibleFingerCounts(overlayConfiguration.trackpadVisibleFingerCounts)
        model.setTrackpadIndicatorEnabled(overlayConfiguration.trackpadIndicatorEnabled)
        model.setMouseIndicatorEnabled(overlayConfiguration.mouseClickIndicatorEnabled)
        model.setDisplayStyle(overlayConfiguration.displayStyle)
    }

    func prepareStageCharacterLimit() {
        // 一次性迁移：旧版本默认值 30 已改为 100。只在首次执行，
        // 否则用户主动设置成 30 会被反复改回 100。
        if !stageMaxCharactersMigrated {
            stageMaxCharactersMigrated = true
            if stageMaxCharacters == 30 {
                stageMaxCharacters = 100
            }
        }
        let stageLimit = min(max(Int(stageMaxCharacters), 1), 100)
        stageMaxCharacters = Double(stageLimit)
        stageMaxCharactersText = String(stageLimit)
    }

    /// 旧版 `overlay.keyFontSize` / `overlay.keyPadding` 由三种模式共用。
    /// 升级后把旧值一次性复制到各模式自己的新键；之后改某个模式的滑杆互不影响。
    func migratePerModeFontSettingsIfNeeded() {
        let defaults = UserDefaults.standard
        if let legacyFontSize = defaults.object(forKey: "overlay.keyFontSize") as? Double {
            for key in ["overlay.keycapsFontSize", "overlay.groupedFontSize", "overlay.stageFontSize"]
            where defaults.object(forKey: key) == nil {
                defaults.set(legacyFontSize, forKey: key)
            }
        }
        if let legacyPadding = defaults.object(forKey: "overlay.keyPadding") as? Double {
            for key in ["overlay.keycapsPadding", "overlay.groupedPadding"]
            where defaults.object(forKey: key) == nil {
                defaults.set(legacyPadding, forKey: key)
            }
        }
    }

    // MARK: - Sections

    var languageSection: some View {
        HStack(spacing: 12) {
            Text("界面语言")
                .font(.subheadline)
                .frame(width: 104, alignment: .leading)
            Picker("界面语言", selection: $interfaceLanguageRawValue) {
                ForEach(InterfaceLanguage.allCases) { language in
                    Text(language.title).tag(language.rawValue)
                }
            }
            .pickerStyle(.menu)
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
    }

    var statusSection: some View {
        HStack(spacing: 14) {
            Image(systemName: model.isMonitoring ? "record.circle.fill" : "record.circle")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(model.isMonitoring ? Color.green : Color.secondary)
                .frame(width: 46, height: 46)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))

            VStack(alignment: .leading, spacing: 4) {
                Text(model.isMonitoring ? "按键显示已开启" : "按键显示已关闭")
                    .font(.headline)
                Text(model.isMonitoring ? "按下的按键会显示在桌面上" : "开启后即可在桌面上查看按键演示")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                if model.isMonitoring {
                    model.stopMonitoring()
                } else {
                    model.startMonitoring()
                }
            } label: {
                Text(model.isMonitoring ? "停止显示" : "开始显示")
                    .frame(minWidth: 92)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.isMonitoring ? .white.opacity(0.14) : .accentColor)
        }
        .padding(18)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(.white.opacity(0.08), lineWidth: 1)
        }
    }

    var displayStyleSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("显示模式", subtitle: "选择独立键帽、按时间分组或 Stage")

            Picker("显示模式", selection: $displayStyleRawValue) {
                ForEach(KeyDisplayStyle.allCases) { style in
                    Text(style.title).tag(style.rawValue)
                }
            }
            .pickerStyle(.segmented)

            HStack(spacing: 16) {
                Group {
                    if displayStyleRawValue == KeyDisplayStyle.stage.rawValue {
                        VStack(spacing: 5) {
                            Text("A  B")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                            Text("⌃   ⌘   ⇧   ⌥")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
                    } else if displayStyleRawValue == KeyDisplayStyle.grouped.rawValue {
                        Text("⌘ A B C×2")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 11)
                            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 13))
                    } else {
                        HStack(spacing: 8) {
                            previewKeycap("A")
                            previewKeycap("⌘")
                            previewKeycap("␣")
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                .frame(width: 190, height: 80)

                VStack(alignment: .leading, spacing: 6) {
                    Text(KeyDisplayStyle(rawValue: displayStyleRawValue)?.title ?? "独立键帽")
                    .font(.headline)
                    Text(
                        displayStyleRawValue == KeyDisplayStyle.stage.rawValue
                            ? "Stage 常驻显示修饰键和最近按键"
                            : displayStyleRawValue == KeyDisplayStyle.grouped.rawValue
                                ? "间隔内的按键收集到同一矩形"
                                : "每个按键单独显示"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    Label("已选择", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tint)
                        .padding(.top, 3)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1)
            }
        }
    }

    var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("字体", subtitle: "所有显示模式共用；字号与内边距在“显示”页按模式单独设置")

            HStack(spacing: 12) {
                Text("首选字体")
                    .font(.subheadline)
                    .frame(width: 104, alignment: .leading)
                fontFamilyPicker
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
    }

    var trackpadSettingsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("触摸板", subtitle: "在浮层中显示触摸板上的 1–4 指动作（实验性功能）")

            VStack(alignment: .leading, spacing: 10) {
                Toggle("显示触摸板手指", isOn: $trackpadIndicatorEnabled)
                    .toggleStyle(.switch)
                    .font(.subheadline)
                    .disabled(!TrackpadTouchMonitor.isSupported)

                Text("手指在触摸板上移动时显示所选的手指数；静止约 0.3 秒后隐藏。需要输入监控权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if !TrackpadTouchMonitor.isSupported {
                    Label("当前系统不支持触摸板监测", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("显示手势")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        ForEach(1...4, id: \.self) { count in
                            trackpadFingerButton(count)
                        }
                    }

                    if trackpadIndicatorEnabled && trackpadFingerMask == 0 {
                        Text("未选择任何手势，触摸指示不会显示")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if !trackpadIndicatorEnabled {
                        Text("开启后可选择要显示的手指数量")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 2)
                .disabled(!trackpadIndicatorEnabled || !TrackpadTouchMonitor.isSupported)
                .opacity(trackpadIndicatorEnabled ? 1 : 0.55)
            }
            .padding(16)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func trackpadFingerButton(_ count: Int) -> some View {
        let bit = 1 << (count - 1)
        let selected = trackpadFingerMask & bit != 0

        return Button {
            if trackpadFingerMask & bit != 0 {
                trackpadFingerMask &= ~bit
            } else {
                trackpadFingerMask |= bit
            }
        } label: {
            VStack(spacing: 5) {
                TrackpadFingerIcon(
                    count: count,
                    size: 24,
                    tint: .fixed(selected ? Color.white : Color.secondary)
                )
                Text("\(count) 指")
                    .font(.caption2)
                    .foregroundStyle(selected ? Color.white : Color.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                selected ? Color.accentColor.opacity(0.28) : Color.white.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        selected ? Color.accentColor.opacity(0.85) : Color.white.opacity(0.08),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(count) 指"))
    }

    var mouseSettingsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("鼠标", subtitle: "在浮层中显示鼠标左键、右键及左右键同时按下")

            VStack(alignment: .leading, spacing: 10) {
                Toggle("显示鼠标点击", isOn: $mouseClickIndicatorEnabled)
                    .toggleStyle(.switch)
                    .font(.subheadline)

                Text("按下鼠标左键、右键或同时按下时显示对应图标；松开约 0.3 秒后隐藏。需要输入监控权限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    mousePreview(state: .left, title: "左键")
                    mousePreview(state: .right, title: "右键")
                    mousePreview(state: .both, title: "左右键")
                }
                .padding(.top, 2)
                .opacity(mouseClickIndicatorEnabled ? 1 : 0.55)
            }
            .padding(16)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func mousePreview(state: MouseClickState, title: LocalizedStringKey) -> some View {
        VStack(spacing: 5) {
            MouseClickIcon(state: state, size: 24, tint: .fixed(.white))
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(
            Color.white.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }

    var groupedSettingsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("分组气泡", subtitle: "按键累积成一整行，超出宽度后新气泡从下方出现，旧气泡上浮；停止输入后停留一段时间再淡出")
            settingSlider(
                "字体大小",
                value: $groupedFontSize,
                range: 12...36,
                valueLabel: "\(Int(groupedFontSize)) pt"
            )
            settingSlider(
                "内边距",
                value: $groupedPadding,
                range: 0...18,
                valueLabel: "\(Int(groupedPadding)) pt"
            )
            settingSlider(
                "停留时长",
                value: $groupDuration,
                range: 0.5...10,
                valueLabel: String(
                    format: String(localized: "%.1f 秒", locale: interfaceLanguage.locale),
                    locale: interfaceLanguage.locale,
                    groupDuration
                ),
                step: 0.1
            )
            Text("停止输入后，气泡保留多久再淡出（持续输入会不断续期）")
                .font(.caption)
                .foregroundStyle(.secondary)
            settingSlider(
                "最大宽度",
                value: $groupWidthRatioPercent,
                range: 20...100,
                valueLabel: "\(Int(groupWidthRatioPercent))%"
            )
            Text("气泡达到屏幕可用宽度的百分比后换新气泡")
                .font(.caption)
                .foregroundStyle(.secondary)
            collapseToggle
        }
        .padding(16)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
    }

    var collapseToggle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("重复按键折叠为 ×N", isOn: $collapseRepeatedKeys)
                .toggleStyle(.switch)
                .font(.subheadline)
            Text("关闭后连续重复的按键会逐个独立显示（A A A），而不是 A×3")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    var stageSettingsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("Stage 设置", subtitle: "停止输入一段时间后，Stage 中的字符会一起清空")
            settingSlider(
                "字体大小",
                value: $stageFontSize,
                range: 12...36,
                valueLabel: "\(Int(stageFontSize)) pt"
            )
            settingSlider(
                "无输入后清空",
                value: $stageDuration,
                range: 0.5...5,
                valueLabel: String(
                    format: String(localized: "%.1f 秒", locale: interfaceLanguage.locale),
                    locale: interfaceLanguage.locale,
                    stageDuration
                ),
                step: 0.1
            )
            HStack(spacing: 12) {
                Text("最多显示字符")
                    .font(.subheadline)
                    .frame(width: 104, alignment: .leading)
                TextField("", text: $stageMaxCharactersText)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 72)
                    .accessibilityLabel("最多显示字符")
                    .onChange(of: stageMaxCharactersText) { _, value in
                        let digits = String(value.filter { $0.isASCII && $0.isNumber }.prefix(3))
                        if digits != value {
                            stageMaxCharactersText = digits
                            return
                        }
                        if let count = Int(digits), count > 0 {
                            stageMaxCharacters = Double(min(count, 100))
                        }
                    }
                    .onSubmit {
                        stageMaxCharactersText = String(Int(stageMaxCharacters))
                    }
                Text("个")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            settingSlider(
                "Stage 宽度",
                value: $stageWidth,
                range: Double(KeyOverlayLayout.minimumStageWidth)...Double(KeyOverlayLayout.maximumStageWidth),
                valueLabel: "\(Int(stageWidth)) pt",
                step: 10
            )
            settingSlider(
                "Stage 高度",
                value: $stageHeight,
                range: Double(KeyOverlayLayout.minimumStageHeight)...Double(KeyOverlayLayout.maximumStageHeight),
                valueLabel: "\(Int(stageHeight)) pt",
                step: 2
            )
            HStack(spacing: 12) {
                Text("空闲时隐藏")
                    .font(.subheadline)
                    .frame(width: 104, alignment: .leading)
                Picker("空闲时隐藏", selection: $stageIdleHideDuration) {
                    Text("永不隐藏").tag(0.0)
                    Text("30 秒").tag(30.0)
                    Text("60 秒").tag(60.0)
                    Text("120 秒").tag(120.0)
                }
                .pickerStyle(.menu)
                Spacer(minLength: 0)
            }
            collapseToggle
        }
        .padding(16)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
    }

    var characterModeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeading("字符大小写", subtitle: "选择字母和符号的显示方式")

            Picker("字符显示", selection: $characterModeRawValue) {
                ForEach(KeyCharacterMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(16)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
    }

    var keycapsSettingsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("键帽设置", subtitle: "松开后保留一段时间，可调整间距、配色与按下时的立体效果")

            settingSlider(
                "字体大小",
                value: $keycapsFontSize,
                range: 12...36,
                valueLabel: "\(Int(keycapsFontSize)) pt"
            )
            settingSlider(
                "内边距",
                value: $keycapsPadding,
                range: 0...18,
                valueLabel: "\(Int(keycapsPadding)) pt"
            )
            settingSlider(
                "松开后显示",
                value: $releaseDuration,
                range: 0...5,
                valueLabel: String(
                    format: String(localized: "%.1f 秒", locale: interfaceLanguage.locale),
                    locale: interfaceLanguage.locale,
                    releaseDuration
                ),
                step: 0.1
            )

            settingSlider(
                "键帽间距",
                value: $keycapSpacing,
                range: 0...24,
                valueLabel: "\(Int(keycapSpacing)) pt"
            )

            Divider().opacity(0.3)

            HStack(spacing: 12) {
                Text("键帽配色")
                    .font(.subheadline)
                    .frame(width: 104, alignment: .leading)
                Picker("键帽配色", selection: $keycapThemeRawValue) {
                    ForEach(KeycapTheme.allCases) { theme in
                        Text(theme.title).tag(theme.rawValue)
                    }
                }
                .pickerStyle(.menu)
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle("按下时的立体效果", isOn: $keycapPressEffect)
                    .toggleStyle(.switch)
                    .font(.subheadline)
                Text("键帽底部带一层亮色侧壁、字符略偏上；按下时侧壁收拢、字符回到正中")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
    }

    var aboutSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "keyboard")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(
                        LinearGradient(
                            colors: [Color.accentColor, Color.accentColor.opacity(0.62)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 16)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text("KKvis")
                        .font(.system(size: 24, weight: .bold))
                    Text("为演示与录屏实时展示键盘操作")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("版本 \(appVersion)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                sectionHeading("关于 KKvis", subtitle: "项目与版本信息")
                if let projectURL = URL(string: "https://github.com/widcardw/kkvis") {
                    Link(destination: projectURL) {
                        Label("项目主页", systemImage: "link")
                    }
                }
                if let releasesURL = URL(string: "https://github.com/widcardw/kkvis/releases") {
                    Link(destination: releasesURL) {
                        Label("发布页面", systemImage: "arrow.down.circle")
                    }
                }
                if let licenseURL = URL(string: "https://github.com/widcardw/kkvis/blob/main/LICENSE") {
                    Link(destination: licenseURL) {
                        Label("MIT 许可证", systemImage: "doc.text")
                    }
                }
            }
            .padding(16)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))

            VStack(alignment: .leading, spacing: 10) {
                sectionHeading("隐私说明", subtitle: "按键事件仅用于绘制屏幕上的按键显示")
                disclaimerSection
            }
            .padding(16)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    var positionSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("显示位置", subtitle: "选择相对屏幕可用区域的位置，并指定显示在哪块屏幕")

            HStack(spacing: 18) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.fixed(34), spacing: 5), count: 3),
                    spacing: 5
                ) {
                    ForEach(OverlayPosition.allCases) { position in
                        let isSelected = position.rawValue == positionRawValue
                        Button {
                            positionRawValue = position.rawValue
                        } label: {
                            Image(systemName: position.symbol)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(isSelected ? .white : .secondary)
                                .frame(width: 34, height: 34)
                                .background(
                                    isSelected ? Color.accentColor : .white.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(position.title)
                        .accessibilityLabel(position.title)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(OverlayPosition(rawValue: positionRawValue)?.title ?? "下方居中")
                        .font(.subheadline.weight(.semibold))
                    Text("按键浮层会固定在所选位置")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))

            VStack(alignment: .leading, spacing: 8) {
                settingSlider(
                    "距屏幕边缘",
                    value: $edgeMargin,
                    range: 0...160,
                    valueLabel: "\(Int(edgeMargin)) pt"
                )
                Text("边距仅对靠边的位置生效")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))

            screenTargetRow
                .padding(16)
                .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    /// 显示屏幕选择：跟随鼠标 / 指定某块显示器。
    var screenTargetRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("显示屏幕")
                    .font(.subheadline)
                    .frame(width: 104, alignment: .leading)
                Picker("显示屏幕", selection: $screenTargetRawValue) {
                    Text("跟随鼠标所在屏幕").tag(OverlayScreenTarget.followMouse.storageValue)
                    ForEach(Array(NSScreen.screens.enumerated()), id: \.element.displayID) { index, screen in
                        Text(screenDisplayName(screen, ordinal: index + 1))
                            .tag(OverlayScreenTarget.screen(displayID: screen.displayID).storageValue)
                    }
                }
                .pickerStyle(.menu)
                Spacer(minLength: 0)
            }
            Text("跟随鼠标时，鼠标在哪块屏幕按键就显示在哪块；若所选屏幕已断开则回退主显示器")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// 屏幕展示名：「显示器 N · 硬件名」，主显示器额外标注。
    /// 只把「显示器 N」这部分做本地化（走 App 选择的语言包），硬件名原样拼接。
    private func screenDisplayName(_ screen: NSScreen, ordinal: Int) -> String {
        let hardwareName = screen.localizedName
        let indexLabel = InterfaceLanguage.localizedFormat("显示器 %d", ordinal)
        if screen.frame.origin == .zero {
            let mainLabel = InterfaceLanguage.localized("主屏幕")
            return "\(indexLabel)（\(mainLabel)）· \(hardwareName)"
        }
        return "\(indexLabel) · \(hardwareName)"
    }

    var disclaimerSection: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hand.raised")
                .foregroundStyle(.secondary)
            Text("仅在你开启时实时监听按键，不读取或保存输入内容。首次使用需要在系统设置中允许“输入监控”。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
    }

    // MARK: - Helpers

    var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "keyboard")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(
                    LinearGradient(
                        colors: [Color.accentColor, Color.accentColor.opacity(0.62)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 16)
                )

            VStack(alignment: .leading, spacing: 4) {
                Text("KKvis")
                    .font(.system(size: 24, weight: .bold))
                Text("为演示与录屏实时展示键盘操作")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    func sectionHeading(_ title: LocalizedStringKey, subtitle: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    func settingSlider(
        _ title: LocalizedStringKey,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        valueLabel: String,
        step: Double = 1
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.subheadline)
                .frame(width: 104, alignment: .leading)
            Slider(value: value, in: range, step: step)
            Text(valueLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
    }

    /// 显示模式里的键帽预览：与浮层一样用"侧壁 + 主体"两层，露出底部月牙，
    /// 跟随用户选择的配色和"按下时的立体效果"开关。
    func previewKeycap(_ title: String) -> some View {
        let size: CGFloat = 38
        let corner = size * 0.25
        let depth = keycapPressEffect ? min(3, size * 0.09) : 0
        let theme = KeycapTheme(rawValue: keycapThemeRawValue) ?? .dark

        return ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(theme.sidewallFill)
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(theme.bodyFill)
                .frame(height: max(0, size - depth))
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(theme.textColor)
                .offset(y: -depth / 2)
                .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(theme.strokeColor, lineWidth: 1)
        }
    }
#endif
}

#if os(macOS)
/// 将 settingsView 的生命周期回调拆分出来，避免庞大表达式导致编译器类型推断超时。
private struct SettingsLifecycleModifier: ViewModifier {
    let view: ContentView

    func body(content: Content) -> some View {
        content
            .onAppear(perform: handleAppear)
            .onChange(of: view.overlayConfiguration) { _, _ in handleConfigurationChange() }
            .modifier(PermissionAlertModifier(model: view.model))
    }

    private func handleAppear() {
        view.migratePerModeFontSettingsIfNeeded()
        view.prepareStageCharacterLimit()
        // 订阅已在 App 启动时建立，这里只需同步一次初始状态。
        view.syncModelWithConfiguration()
        view.overlayController.update(
            keys: view.model.displayedKeys,
            groups: view.model.groups,
            pressedKeyCodes: view.model.pressedKeyCodes,
            stageHasFilled: view.model.stageHasFilled,
            stageIsHidden: view.model.stageIsHidden,
            trackpadTouchCount: view.model.trackpadTouchCount,
            touchBubble: view.model.touchBubble,
            mouseClickState: view.model.mouseClickState,
            mouseBubble: view.model.mouseBubble,
            configuration: view.overlayConfiguration
        )
    }

    private func handleConfigurationChange() {
        view.syncModelWithConfiguration()
        view.pushOverlayUpdate()
    }
}
#endif

#if os(macOS)
private struct PermissionAlertModifier: ViewModifier {
    let model: KeyDisplayModel

    func body(content: Content) -> some View {
        content.alert(
            "需要“输入监控”权限",
            isPresented: Binding(
                get: { model.showPermissionAlert },
                set: { model.showPermissionAlert = $0 }
            )
        ) {
            Button("打开系统设置") { model.openInputMonitoringSettings() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("允许 kkvis 在系统设置的“隐私与安全性 → 输入监控”中访问按键事件，然后返回并重新开启显示。")
        }
    }
}
#endif

#if os(macOS)
/// 设置窗口打开期间监听字体册变化（安装/移除字体），重建"首选字体"菜单。
/// 只在窗口打开时持有，窗口关闭后自动注销，不会在后台空转。
private struct FontFamilyCatalogModifier: ViewModifier {
    @Binding var catalog: FontFamilyCatalog

    func body(content: Content) -> some View {
        content
            .onAppear { catalog = ContentView.currentFontCatalog() }
            .onReceive(NotificationCenter.default.publisher(for: FontFamilyMonitor.didChange)) { _ in
                catalog = ContentView.currentFontCatalog()
            }
    }
}

enum FontFamilyMonitor {
    /// 字体册新增/移除字体后发出，设置窗口据此刷新菜单。
    static let didChange = Notification.Name("KKVisFontFamiliesDidChange")
}
#endif
