// SPDX-License-Identifier: MIT

import AppKit
import Combine
import Darwin
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let configStore = ConfigStore.shared
    private let environment = FrontAppTracker.shared
    private let state = AppState()
    @MainActor private var _clipboard: ClipboardController?
    @MainActor private var _fileSearch: FileSearchController?
    @MainActor private var _translation: TranslationController?
    @MainActor private var _screenCapture: ScreenCaptureController?
    @MainActor private var _screenRecorder: ScreenRecorderController?
    @MainActor private let memoryPressureResponder = MemoryPressureResponder()
    @MainActor private var activeMenus: ActiveMenuTracker!
    private var eventTaps: EventTapService!
    private var statusMenu: StatusMenu!
    private var statusTrioItem: StatusTrioStatusItem!
    private var settingsWindow: SettingsWindowController!

    private var permissionTimer: Timer?
    private var permissionTimerInterval: TimeInterval = 0
    private var subscriptions: Set<AnyCancellable> = []
    private var lifecycleToken: UUID?
    private var appObservers: [NSObjectProtocol] = []
    private var terminationSignal: DispatchSourceSignal?
    private let launchedAt = ProcessInfo.processInfo.systemUptime
    private var pollingEnabled = false
    private var timersPaused: Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { SystemLifecycleMonitor.shared.isPaused }
    }

    @MainActor private func ensureClipboard() -> ClipboardController {
        if let existing = _clipboard { return existing }
        let controller: ClipboardController
        if SelfTest.isRequested {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PrismKit自测剪贴板-\(UUID().uuidString)")
            controller = ClipboardController(configStore: configStore, store: ClipboardStore(directory: dir))
        } else {
            controller = ClipboardController(configStore: configStore)
        }
        controller.sync.onIncomingPairing = { [weak self] in
            self?.settingsWindow.showClipboardSync()
        }
        _clipboard = controller
        return controller
    }

    @MainActor private func ensureFileSearch() -> FileSearchController {
        if let existing = _fileSearch { return existing }
        let controller = FileSearchController(configStore: configStore)
        controller.onOpenTranslation = { [weak self] text, target, prefilled in
            self?.ensureTranslation().show(text: text, target: target, prefilledResult: prefilled)
        }
        controller.onSystemAction = { [weak self] action in
            MainActor.assumeIsolated { self?.runSystemQuickAction(action) }
        }
        controller.applyConfig()
        _fileSearch = controller
        return controller
    }

    @MainActor private func runSystemQuickAction(_ action: SystemQuickAction) {
        let deps = SystemActionDependencies(
            toggleKeepAwake: {
                if KeepAwakeManager.shared.manualMode == .off {
                    KeepAwakeManager.shared.start(.indefinite)
                } else {
                    KeepAwakeManager.shared.stop()
                }
            },
            togglePresentationMode: { [weak self] in
                guard self?.configStore.config.enhancements.presentationModeEnabled == true else { return }
                PresentationModeManager.shared.toggle()
            },
            toggleMicMute: {
                _ = MicrophoneLocker.shared.toggleMute()
            },
            togglePins: { [weak self] in
                guard let self,
                      self.configStore.config.capture.enabled,
                      self.configStore.config.capture.enableScreenPins else { return }
                self.configureScreenPins()
                _ = ScreenPins.shared.toggleAllVisibility()
            },
            startScreenshot: { [weak self] in
                guard let self, self.configStore.config.capture.enabled else { return }
                self.ensureScreenCapture().start(.image)
            },
            startCaptureTranslate: { [weak self] in
                guard let self,
                      self.configStore.config.capture.enabled,
                      self.configStore.config.translation.enabled else { return }
                self.ensureScreenCapture().start(.translate)
            },
            openPhoneShare: { [weak self] in
                guard self?.configStore.config.clipboard.phoneShareEnabled == true else { return }
                PhoneSharePresenter.showReceiveFromPhone()
            },
            openArchiveWorkbench: { [weak self] in
                guard self?.configStore.config.archive.enabled == true else { return }
                ArchiveWindowController.shared.show()
            },
            openLocalModelsWorkbench: { [weak self] in
                guard self?.configStore.config.localModels.enabled == true else { return }
                LocalModelWindowController.shared.show()
            },
            openAISessionsWorkbench: { [weak self] in
                guard self?.configStore.config.aiSessions.enabled == true else { return }
                AISessionWindowController.shared.show()
            },
            startScrollCapture: { [weak self] in
                guard let self,
                      self.configStore.config.capture.enabled,
                      self.configStore.config.capture.enableScrollingCapture else { return }
                self.ensureScreenCapture().start(.scroll)
            },
            startColorPicker: { [weak self] in
                guard let self, self.configStore.config.capture.enabled else { return }
                self.ensureScreenCapture().start(.colorPicker)
            },
            startRecording: { [weak self] in
                guard let self, self.configStore.config.recording.enabled else { return }
                self.ensureScreenRecorder().startAreaRecording()
            }
        )
        SystemActionExecutor.execute(action, dependencies: deps)
    }

    @MainActor private func ensureTranslation() -> TranslationController {
        if let existing = _translation { return existing }
        let controller = TranslationController(configStore: configStore)
        controller.onOpenSettings = { [weak self] in
            self?.refreshPermissionsNow()
            self?.settingsWindow.show(tab: .translation, reveal: .translationProvider)
        }
        controller.applyConfig()
        _translation = controller
        return controller
    }

    @MainActor private func configureScreenPins() {
        ScreenPins.shared.captureConfig = { [weak self] in self?.configStore.config.capture ?? CaptureConfig() }
        ScreenPins.shared.copyAtLogical1x = { [weak self] in self?.configStore.config.capture.copyAtLogical1x ?? false }
        ScreenPins.shared.beautifierPreset = { [weak self] in self?.configStore.config.capture.beautifierPreset ?? "macOS" }
        ScreenPins.shared.translationConfig = { [weak self] in self?.configStore.config.translation ?? TranslationConfig() }
        ScreenPins.shared.onOpenTranslation = { [weak self] text, target in
            self?.ensureTranslation().show(text: text, target: target)
        }
    }

    @MainActor private func ensureScreenCapture() -> ScreenCaptureController {
        if let existing = _screenCapture { return existing }
        let controller = ScreenCaptureController(releaseMenuInput: { [weak self] in
            await self?.activeMenus?.releaseInputForCapture() ?? false
        }, defaultSaveDirectory: { [weak self] in
            let path = self?.configStore.config.capture.saveDirectory.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
        })
        controller.captureConfig = { [weak self] in self?.configStore.config.capture ?? CaptureConfig() }
        controller.onColorFormatChanged = { [weak self] format in
            guard let self, self.configStore.config.capture.defaultColorFormat != format else { return }
            self.configStore.config.capture.defaultColorFormat = format
        }
        controller.onWindowsOnlyChanged = { [weak self] windowsOnly in
            let detect = !windowsOnly
            guard let self, self.configStore.config.capture.detectUIElements != detect else { return }
            self.configStore.config.capture.detectUIElements = detect
        }
        controller.onHideKeyHintsChanged = { [weak self] hidden in
            let show = !hidden
            guard let self, self.configStore.config.capture.showKeyHints != show else { return }
            self.configStore.config.capture.showKeyHints = show
        }
        controller.copyAtLogical1x = { [weak self] in self?.configStore.config.capture.copyAtLogical1x ?? false }
        controller.beautifierPreset = { [weak self] in self?.configStore.config.capture.beautifierPreset ?? "macOS" }
        controller.translationConfig = { [weak self] in self?.configStore.config.translation ?? TranslationConfig() }
        controller.recordingConfig = { [weak self] in self?.configStore.config.recording ?? RecordingConfig() }
        controller.onOpenTranslation = { [weak self] text, target, prefilled in
            self?.ensureTranslation().show(text: text, target: target, prefilledResult: prefilled)
        }
        controller.onRecordRegionPicked = { [weak self] region in
            self?.ensureScreenRecorder().present(region: region)
        }
        controller.applyConfig(configStore.config.capture)
        configureScreenPins()
        _screenCapture = controller
        return controller
    }

    @MainActor private func ensureScreenRecorder() -> ScreenRecorderController {
        if let existing = _screenRecorder { return existing }
        let controller = ScreenRecorderController()
        controller.recordingConfig = { [weak self] in self?.configStore.config.recording ?? RecordingConfig() }
        controller.onStartAreaSelection = { [weak self] in
            self?.ensureScreenCapture().start(.record)
        }
        controller.releaseMenuInput = { [weak self] in
            await self?.activeMenus?.releaseInputForCapture() ?? false
        }
        controller.applyConfig(configStore.config.recording)
        _screenRecorder = controller
        return controller
    }

    @MainActor private func isCaptureModeEnabled(_ mode: CaptureMode) -> Bool {
        let config = configStore.config
        switch mode {
        case .record:
            return config.recording.enabled
        case .translate:
            return config.capture.enabled && config.translation.enabled
        case .scroll:
            return config.capture.enabled && config.capture.enableScrollingCapture
        case .barcode:
            return config.capture.enabled && config.capture.enableBarcodeScan
        case .image, .text, .colorPicker, .ruler:
            return config.capture.enabled
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        handleTerminationSignal()
        CapsLockLeftovers.restore()
        ClipboardFileExport.cleanDragCache()
        MainMenu.install()
        CaptureBarcode.subprocessRecognizer = { image, isCancelled in
            ContentExtractor.recognizeBarcodeInSubprocess(in: image, isCancelled: isCancelled)
        }
        environment.onApplicationWillSwitch = { [weak self] previous in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.configStore.config.clipboard.enabled {
                    self._clipboard?.recordBeforeAppSwitch(from: previous)
                }
                CaptureClipboard.general.refreshIfNeeded()
            }
        }
        environment.start()
        PresentationModeManager.shared.configure(
            configProvider: { [weak self] in
                self?.configStore.config.enhancements ?? SystemEnhancementsConfig()
            },
            clipboardIsPaused: { [weak self] in
                self?._clipboard?.isRecordingPaused ?? false
            },
            setClipboardPaused: { [weak self] paused in
                guard let self, self.configStore.config.clipboard.enabled else { return }
                self.ensureClipboard().setRecordingPaused(paused)
            }
        )

        let keyboard = KeyboardEngine(config: configStore.keyboardSnapshot, environment: environment) { [weak self] command in
            self?.run(command)
        }
        keyboard.onCopyOrCut = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.configStore.config.clipboard.enabled {
                    self._clipboard?.noteCopyShortcut()
                }
                if CaptureClipboard.general.containsScreenshot {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        CaptureClipboard.general.refreshIfNeeded()
                    }
                }
            }
        }
        eventTaps = EventTapService(keyboard: keyboard)
        eventTaps.onStateChanged = { [weak self] running in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.state.eventTapRunning != running {
                    self.state.eventTapRunning = running
                    self.logPermissionsIfChanged()
                    self.schedulePermissionTimer()
                }
            }
        }

        settingsWindow = SettingsWindowController(configStore: configStore, state: state) { [weak self] in
            guard let self else { return ClipboardController(configStore: ConfigStore.shared) }
            return self.ensureClipboard()
        }
        settingsWindow.onVisibilityChanged = { [weak self] _ in self?.schedulePermissionTimer() }
        activeMenus = ActiveMenuTracker()
        statusMenu = StatusMenu(
            configStore: configStore,
            state: state,
            activeMenus: activeMenus,
            openSettings: { [weak self] tab in
                self?.refreshPermissionsNow()
                self?.settingsWindow.show(tab: tab)
            },
            openClipboard: { [weak self] in
                MainActor.assumeIsolated { self?.showClipboard() }
            },
            openFileSearch: { [weak self] in
                MainActor.assumeIsolated {
                    self?._clipboard?.hide()
                    self?.ensureFileSearch().summon()
                }
            },
            openTranslation: { [weak self] in
                MainActor.assumeIsolated {
                    self?._clipboard?.hide()
                    self?.ensureTranslation().show()
                }
            },
            capture: { [weak self] mode in
                MainActor.assumeIsolated {
                    guard let self, self.isCaptureModeEnabled(mode) else { return }
                    if mode == .record {
                        self.ensureScreenRecorder().startAreaRecording(fromMenu: true)
                    } else {
                        self.ensureScreenCapture().start(mode)
                    }
                }
            },
            captureDelayed: { [weak self] mode, seconds in
                MainActor.assumeIsolated {
                    guard let self, self.isCaptureModeEnabled(mode) else { return }
                    self.ensureScreenCapture().startDelayed(mode, seconds: seconds)
                }
            },
            startRecording: { [weak self] fullscreen in
                MainActor.assumeIsolated {
                    let rec = self?.ensureScreenRecorder()
                    if fullscreen {
                        rec?.startFullscreenRecording(fromMenu: true)
                    } else {
                        rec?.startAreaRecording(fromMenu: true)
                    }
                }
            },
            pinClipboard: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self,
                          self.configStore.config.capture.enabled,
                          self.configStore.config.capture.enableScreenPins else { return }
                    self.configureScreenPins()
                    ScreenPins.shared.showClipboard()
                }
            }
        )
        statusTrioItem = StatusTrioStatusItem(
            configStore: configStore,
            activeMenus: activeMenus,
            openSettings: { [weak self] tab in
                self?.refreshPermissionsNow()
                self?.settingsWindow.show(tab: tab)
            }
        )

        // 发现新版本时弹出“软件更新”窗口。自动检查发现的不抢键盘
        Updater.shared.onFound = { _, manual in UpdateWindowController.shared.showNewVersion(activate: manual) }
        PermissionGuide.shared.onActiveChanged = { [weak self] in self?.schedulePermissionTimer() }

        configStore.$config
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] config in
                self?.applyConfig(config)
            }
            .store(in: &subscriptions)

        installLifecycleObservers()
        MainActor.assumeIsolated {
            memoryPressureResponder.start { [weak self] level in
                self?.handleMemoryPressure(level)
            }
        }
        appObservers.append(NotificationCenter.default.addObserver(forName: .openFileSearch, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?._clipboard?.hide()
                self?.ensureFileSearch().show()
            }
        })
        appObservers.append(NotificationCenter.default.addObserver(forName: .openTranslation, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?._clipboard?.hide()
                self?.ensureTranslation().show()
            }
        })
        appObservers.append(NotificationCenter.default.addObserver(forName: .startCapture, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self,
                      let mode = note.userInfo?["mode"] as? CaptureMode,
                      self.isCaptureModeEnabled(mode) else { return }
                if let delay = note.userInfo?["delay"] as? Int, delay > 0 {
                    self.ensureScreenCapture().startDelayed(mode, seconds: delay)
                } else if mode == .record {
                    self.ensureScreenRecorder().startAreaRecording()
                } else {
                    self.ensureScreenCapture().start(mode)
                }
            }
        })
        appObservers.append(NotificationCenter.default.addObserver(forName: .startRecording, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, self.configStore.config.recording.enabled else { return }
                let fullscreen = (note.userInfo?["fullscreen"] as? Bool) ?? false
                if fullscreen {
                    self.ensureScreenRecorder().startFullscreenRecording()
                } else {
                    self.ensureScreenRecorder().startAreaRecording()
                }
            }
        })
        appObservers.append(NotificationCenter.default.addObserver(forName: .openPhoneShare, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.configStore.config.clipboard.phoneShareEnabled else { return }
                PhoneSharePresenter.showReceiveFromPhone()
            }
        })
        appObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      self.configStore.config.downloads.enabled,
                      self.configStore.config.downloads.clipboardDetectionMode == .onAppActivate,
                      DownloadWorkbenchWindowController.shared.isVisible else { return }
                DownloadWorkbenchController.shared.checkClipboardOnAppActivate()
            }
        })
        if configStore.config.downloads.enabled
            && configStore.config.downloads.restartResumePolicy == .autoResume
            && DownloadWorkbenchController.hasAutoResumableTasksOnDisk() {
            MainActor.assumeIsolated {
                _ = DownloadWorkbenchController.shared
            }
        }
        appObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.configStore.config.display.keyboardBrightnessControlEnabled
                    || self.configStore.config.display.keyboardVolumeControlEnabled {
                    DisplayExternalController.shared.refreshKnownExternalDisplays()
                }
            }
        })

        applyConfig(configStore.config)
        NSApp.servicesProvider = PrismKitServicesProvider.shared
        NSUpdateDynamicServices()
        ArchiveWindowController.shared.onOpenSettings = { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshPermissionsNow()
                self?.settingsWindow.show(tab: .archive)
            }
        }
        DownloadWorkbenchWindowController.shared.onOpenSettings = { [weak self] item in
            MainActor.assumeIsolated {
                self?.refreshPermissionsNow()
                if let item {
                    self?.settingsWindow.show(tab: .downloads, reveal: item)
                } else {
                    self?.settingsWindow.show(tab: .downloads)
                }
            }
        }
        LocalModelWindowController.shared.onOpenSettings = { [weak self] item in
            MainActor.assumeIsolated {
                self?.refreshPermissionsNow()
                if let item {
                    self?.settingsWindow.show(tab: .localModels, reveal: item)
                } else {
                    self?.settingsWindow.show(tab: .localModels)
                }
            }
        }
        if configStore.config.localModels.enabled && configStore.config.localModels.gatewayAutoStart {
            MainActor.assumeIsolated {
                LocalModelController.shared.startGatewayIfNeeded()
                Task { await LocalModelController.shared.refreshAll() }
            }
        }
        AISessionWindowController.shared.onOpenSettings = { [weak self] item in
            MainActor.assumeIsolated {
                self?.refreshPermissionsNow()
                if let item {
                    self?.settingsWindow.show(tab: .aiSessions, reveal: item)
                } else {
                    self?.settingsWindow.show(tab: .aiSessions)
                }
            }
        }
        AISessionWindowController.shared.configStoreProvider = { [weak self] in
            self?.configStore
        }
        AISessionWindowController.shared.configBindingProvider = { [weak self] in
            Binding(
                get: { self?.configStore.config.aiSessions ?? AISessionConfig() },
                set: { newValue in
                    guard let self else { return }
                    self.configStore.config.aiSessions = newValue
                }
            )
        }
        AISessionController.shared.onConfigMutated = { [weak self] updated in
            MainActor.assumeIsolated {
                guard let self, self.configStore.config.aiSessions != updated else { return }
                self.configStore.config.aiSessions = updated
            }
        }
        AISessionWindowController.shared.memoryConfigBindingProvider = { [weak self] in
            Binding(
                get: { self?.configStore.config.aiMemory ?? AIMemoryConfig() },
                set: { newValue in
                    guard let self else { return }
                    self.configStore.config.aiMemory = newValue
                }
            )
        }
        AIMemoryController.shared.onConfigMutated = { [weak self] updated in
            MainActor.assumeIsolated {
                guard let self, self.configStore.config.aiMemory != updated else { return }
                self.configStore.config.aiMemory = updated
            }
        }
        AISessionController.shared.attachMemoryGatewayDelegate(AIMemoryController.shared)
        if configStore.config.aiSessions.enabled {
            MainActor.assumeIsolated {
                AISessionController.shared.applyConfig(configStore.config.aiSessions)
                AISessionController.shared.startIfNeeded()
            }
        }
        if configStore.config.aiMemory.enabled {
            MainActor.assumeIsolated {
                AIMemoryController.shared.applyConfig(configStore.config.aiMemory)
                AIMemoryController.shared.startIfNeeded()
            }
        }
        startEventTapsIfPossible()

        if GuideTest.isRequested {
            let test = GuideTest { [weak self] in self?.settingsWindow.show(tab: .general) }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await test.run(state: self.state)
                AppState.bypassQuitConfirmation = true
                NSApp.terminate(nil)
            }
            return
        }

        if SelfTest.isRequested {
            startPermissionPolling()
            let test = SelfTest(config: configStore.config, layout: keyboard.currentLayout(), clipboard: ensureClipboard(),
                                fileSearch: ensureFileSearch()) { [weak self] tab in
                self?.settingsWindow.show(tab: tab)
            }
            Task { @MainActor in
                // 等事件拦截和键盘设备都准备好
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await test.run()
                AppState.bypassQuitConfirmation = true
                NSApp.terminate(nil)
            }
            return
        }

        // 匿名装机报告（自测和授权引导测试已经在上面返回了）
        InstallReport.start()

        let clipboardNeedsSetup = configStore.config.clipboard.enabled && state.pasteboardAccess != .allowed
        if !state.allGood || clipboardNeedsSetup {
            if !state.accessibilityGranted { Permissions.requestAccessibility() }
            if !state.inputMonitoringGranted { Permissions.requestInputMonitoring() }
            settingsWindow.show(tab: .general)
        } else if CommandLine.arguments.contains(AppState.showSettingsArgument) {
            // 授权引导重启 PrismKit 之后，回到设置窗口
            settingsWindow.show(tab: .general)
        }
        startPermissionPolling()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !AppState.bypassQuitConfirmation,
              configStore.config.downloads.confirmOnQuitWithActiveDownloads,
              DownloadWorkbenchController.isInstantiated else {
            return .terminateNow
        }
        let activeCount = MainActor.assumeIsolated { DownloadWorkbenchController.shared.activeCount }
        guard activeCount > 0 else { return .terminateNow }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("仍有 %ld 个下载任务正在进行", activeCount)
        alert.informativeText = L("退出前将暂停任务并保存断点控制文件，下次打开 PrismKit 可继续下载。")
        alert.addButton(withTitle: L("暂停并退出"))
        alert.addButton(withTitle: L("取消"))
        let response = alert.runModal()
        return response == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { memoryPressureResponder.stop() }
        permissionTimer?.invalidate()
        permissionTimer = nil
        if let token = lifecycleToken {
            lifecycleToken = nil
            SystemLifecycleMonitor.shared.removeObserver(token)
        }
        appObservers.forEach { NotificationCenter.default.removeObserver($0) }
        appObservers.removeAll()
        eventTaps?.stop()
        PerformanceMonitor.shared.stop()
        if StatusTrioService.isInstantiated { StatusTrioService.shared.stop() }
        if ChargingManager.isInstantiated {
            ChargingManager.shared.shutdown()
        }
        if FanControlManager.isInstantiated {
            FanControlManager.shared.shutdown()
        }
        if PresentationModeManager.isInstantiated {
            PresentationModeManager.shared.deactivateIfNeeded(synchronous: true)
        }
        if MicrophoneLocker.isInstantiated { MicrophoneLocker.shared.stop() }
        if InputSourceSwitcher.isInstantiated { InputSourceSwitcher.shared.stop() }
        if KeepAwakeManager.isInstantiated { KeepAwakeManager.shared.prepareForQuit() }
        if DisplaySoftwareDimmer.isInstantiated { DisplaySoftwareDimmer.shared.clearAll() }
        AreaRecorder.shared.cancelIfRecording()
        PhoneSharePresenter.stopAll()
        if FileIndex.isSharedInstantiated { FileIndex.shared.prepareForQuit() }
        if ContentIndex.isSharedInstantiated { ContentIndex.shared.prepareForQuit() }
        SpotlightContentSearch.shared.cancelAll()
        ContentExtractor.terminateAllHelpers()
        if ArchiveController.isInstantiated {
            MainActor.assumeIsolated {
                ArchiveController.shared.cancelAllTasks()
                ArchiveController.shared.detachAllDMGsSync()
                ArchiveController.shared.cleanupAllPreviewCaches()
            }
        }
        MainActor.assumeIsolated {
            if LocalModelController.isInstantiated {
                LocalModelController.shared.shutdownSync()
            }
            if AISessionController.isInstantiated {
                AISessionController.shared.shutdownSync()
            }
            if DownloadWorkbenchController.isInstantiated {
                DownloadWorkbenchController.shared.shutdownSync()
            } else if DownloadEngineService.isInstantiated {
                DownloadEngineService.shared.shutdownSync()
            }
        }
        _clipboard?.stopSync()
        ClipboardFileExport.cleanDragCache()
        if !SelfTest.isRequested { _clipboard?.store.saveNow() }
    }

    /// 再次打开程序（例如在“应用程序”里双击或点击程序坞图标）时优先恢复已打开的独立窗口，否则显示设置窗口。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if MainActor.assumeIsolated({ StandaloneWindowCoordinator.shared.restoreOpenWindows() }) {
            return true
        }
        refreshPermissionsNow()
        settingsWindow.show()
        return true
    }

    /// 响应访达双击关联压缩包/DMG、「打开方式」传入的文件路径，或 FinderSync 扩展发来的 `prismkit://` 指令与下载链接/种子文件。
    func application(_ sender: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            let downloadsEnabled = configStore.config.downloads.enabled
            let archiveEnabled = configStore.config.archive.enabled
            let dmgBehavior = configStore.config.archive.dmgOpenBehavior
            var fileURLs: [URL] = []
            var downloadURLStrings: [String] = []
            var torrentFiles: [URL] = []

            for url in urls {
                if url.scheme?.lowercased() == "prismkit",
                   url.host?.lowercased() == "download",
                   let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                    let targets = (components.queryItems ?? [])
                        .filter { $0.name == "url" }
                        .compactMap(\.value)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    if downloadsEnabled {
                        downloadURLStrings.append(contentsOf: targets)
                    }
                    continue
                }
                if DownloadRedactor.isMagnetURI(url.absoluteString) {
                    if downloadsEnabled {
                        downloadURLStrings.append(url.absoluteString)
                    }
                    continue
                }
                if url.isFileURL && url.pathExtension.lowercased() == "torrent" {
                    if downloadsEnabled {
                        torrentFiles.append(url)
                    }
                    continue
                }
                guard archiveEnabled else { continue }
                if let action = ArchiveActionURLParser.parse(url) {
                    guard configStore.config.archive.finderContextMenuEnabled else { continue }
                    PrismKitServicesProvider.shared.handleActionRequest(action)
                } else if url.isFileURL {
                    if ArchiveFormat.isExcludedSoftwareOrContainer(url) {
                        continue
                    }
                    if url.pathExtension.lowercased() == "dmg" && dmgBehavior != .smartWorkbench {
                        ArchiveDMGService.openWithSystemDiskImageMounter(url)
                    } else {
                        fileURLs.append(url)
                    }
                }
            }
            if !downloadURLStrings.isEmpty || !torrentFiles.isEmpty {
                DownloadWorkbenchWindowController.shared.show(
                    openNewDownload: !downloadURLStrings.isEmpty,
                    initialURLs: downloadURLStrings,
                    torrentFiles: torrentFiles
                )
            }
            if !fileURLs.isEmpty {
                ArchiveWindowController.shared.show(opening: fileURLs)
            }
        }
    }

    /// 被 kill 等方式结束时也走正常退出流程，确保退出前保存状态。
    private func handleTerminationSignal() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            AppState.bypassQuitConfirmation = true
            NSApp.terminate(nil)
        }
        source.resume()
        terminationSignal = source
    }

    // MARK: - 剪贴板

    /// 打开剪贴板历史（⌥V）。文件搜索框开着时叠在它上面，选中的直接填进搜索框
    @MainActor private func showClipboard() {
        let clipboard = ensureClipboard()
        if _fileSearch?.isVisible == true, let host = _fileSearch?.clipboardHost() {
            clipboard.show(in: host)
        } else {
            clipboard.show()
        }
    }

    /// 键盘引擎先切回主线程再调用这里
    @MainActor private func run(_ command: SystemCommand) {
        switch command {
        case .clipboardHistory:
            if _clipboard?.isVisible == true { _clipboard?.close() } else { showClipboard() }
        case .pastePlainText:
            if _clipboard != nil || configStore.config.clipboard.enabled {
                ensureClipboard().pastePlainTextNow()
            } else {
                ClipboardController.pastePlainTextDirectly()
            }
        case .fileSearch:
            _clipboard?.hide()
            ensureFileSearch().summon()
        case .openSettings:
            refreshPermissionsNow()
            settingsWindow.show()
        case .openArchive:
            guard configStore.config.archive.enabled else { return }
            ArchiveWindowController.shared.show()
        case .openDownloadWorkbench:
            guard configStore.config.downloads.enabled else { return }
            DownloadWorkbenchWindowController.shared.show()
        case .openLocalModels:
            guard configStore.config.localModels.enabled else { return }
            LocalModelWindowController.shared.show()
        case .openAISessions:
            guard configStore.config.aiSessions.enabled else { return }
            AISessionWindowController.shared.show()
        case .finishScrollingCapture:
            _screenCapture?.finishScrolling()
        case .cancelScrollingCapture:
            _screenCapture?.cancelScrolling()
        case .capture(let mode):
            guard isCaptureModeEnabled(mode) else { return }
            if mode == .record {
                ensureScreenRecorder().startAreaRecording()
            } else {
                ensureScreenCapture().start(mode)
            }
        case .startRecording:
            guard configStore.config.recording.enabled else { return }
            ensureScreenRecorder().startAreaRecording()
        case .toggleMicrophoneMute:
            MicrophoneLocker.shared.toggleMute()
        case .togglePresentationMode:
            guard configStore.config.enhancements.presentationModeEnabled else { return }
            PresentationModeManager.shared.toggle()
        case .toggleAllPins:
            guard configStore.config.capture.enabled, configStore.config.capture.enableScreenPins else { return }
            configureScreenPins()
            _ = ScreenPins.shared.toggleAllVisibility()
        case .openTranslation:
            _clipboard?.hide()
            ensureTranslation().toggle()
        case .translateSelection:
            _clipboard?.hide()
            ensureTranslation().translateSelection()
        case .quitGuardHint(let appName, let mode):
            EnhancementHUD.shared.show(symbol: "command", text: QuitGuard.hintText(appName: appName, mode: mode), duration: 1.1)
        case .adjustExternalBrightness(let displayID, let delta):
            DisplayExternalController.shared.adjustBrightness(displayID: displayID, delta: delta, configStore: configStore)
        case .adjustExternalVolume(let displayID, let delta):
            DisplayExternalController.shared.adjustVolume(displayID: displayID, delta: delta)
        case .toggleExternalMute(let displayID):
            DisplayExternalController.shared.toggleMute(displayID: displayID)
        case .expandSnippet(let itemID, let triggerLength):
            ensureClipboard().expandSnippet(itemID: itemID, triggerLength: triggerLength)
        }
    }

    @MainActor private func applyConfig(_ config: AppConfig) {
        if config.clipboard.enabled {
            ensureClipboard().applyConfig()
        } else {
            _clipboard?.applyConfig()
        }
        if !config.clipboard.phoneShareEnabled {
            PhoneSharePresenter.stopAll()
        }
        _screenCapture?.applyConfig(config.capture)
        _screenRecorder?.applyConfig(config.recording)
        if !config.enhancements.presentationModeEnabled,
           PresentationModeManager.isInstantiated,
           PresentationModeManager.shared.isActive {
            PresentationModeManager.shared.deactivate()
        }
        if !config.archive.enabled {
            ArchiveWindowController.shared.closeIfVisible()
        }
        ArchiveSystemIntegration.syncFinderExtensionIfNeeded(
            enabled: config.archive.enabled && config.archive.finderContextMenuEnabled
        )
        if !config.downloads.enabled {
            DownloadWorkbenchWindowController.shared.closeIfVisible()
        }
        if DownloadWorkbenchController.isInstantiated {
            DownloadWorkbenchController.shared.applyConfig(config.downloads)
        }
        if !config.localModels.enabled {
            LocalModelWindowController.shared.closeIfVisible()
        }
        if LocalModelController.isInstantiated {
            LocalModelController.shared.applyConfig(config.localModels)
        } else if config.localModels.enabled && config.localModels.gatewayAutoStart {
            LocalModelController.shared.startGatewayIfNeeded()
        }
        if !config.aiSessions.enabled {
            AISessionWindowController.shared.closeIfVisible()
        }
        if AISessionController.isInstantiated {
            AISessionController.shared.applyConfig(config.aiSessions)
        } else if config.aiSessions.enabled {
            AISessionController.shared.applyConfig(config.aiSessions)
            AISessionController.shared.startIfNeeded()
        }
        if AIMemoryController.isInstantiated {
            AIMemoryController.shared.applyConfig(config.aiMemory)
        } else if config.aiMemory.enabled {
            AIMemoryController.shared.applyConfig(config.aiMemory)
            AIMemoryController.shared.startIfNeeded()
        }
        let needsLocalFileSearch = config.fileSearch.enabled
            && config.fileSearch.activated
            && config.fileSearch.searchContents
            && config.fileSearch.contentEngine == .local
        if needsLocalFileSearch || _fileSearch != nil || FileIndex.isSharedInstantiated || ContentIndex.isSharedInstantiated {
            ensureFileSearch().applyConfig()
        }
        if config.translation.enabled && config.translation.contextMenuEnabled || _translation != nil {
            ensureTranslation().applyConfig()
        }
        let presentationLockMic = PresentationModeManager.isInstantiated
            && PresentationModeManager.shared.isActive
            && config.enhancements.presentationMicBehavior == .forceLock
        if config.enhancements.lockMicrophoneEnabled || presentationLockMic || MicrophoneLocker.isInstantiated {
            MicrophoneLocker.shared.apply(
                enabled: config.enhancements.lockMicrophoneEnabled || presentationLockMic,
                targetUID: config.enhancements.lockedMicrophoneUID
            )
        }
        if config.enhancements.autoSwitchInputSourceEnabled || config.enhancements.inputSourceIndicatorEnabled || InputSourceSwitcher.isInstantiated {
            InputSourceSwitcher.shared.apply(
                enabled: config.enhancements.autoSwitchInputSourceEnabled,
                indicatorEnabled: config.enhancements.inputSourceIndicatorEnabled,
                rememberPerApp: config.enhancements.rememberInputSourcePerApp,
                rules: config.enhancements.appInputSourceRules
            )
        }
        if !config.enhancements.keepAwakeApps.isEmpty || KeepAwakeManager.hasPersistedSession() || KeepAwakeManager.isInstantiated {
            KeepAwakeManager.shared.configure(
                stopOnBattery: config.enhancements.keepAwakeStopOnBattery,
                watchApps: config.enhancements.keepAwakeApps
            )
        }
        if !config.display.softwareDimLevels.isEmpty || DisplaySoftwareDimmer.isInstantiated {
            DisplaySoftwareDimmer.shared.applyLevels(config.display.softwareDimLevels)
        }
        if config.display.keyboardBrightnessControlEnabled || config.display.keyboardVolumeControlEnabled {
            DisplayExternalController.shared.refreshKnownExternalDisplays()
        }
        if config.charging.mode != .system || ChargingManager.isInstantiated {
            ChargingManager.shared.applyConfig(config.charging, configStore: configStore)
        }
        Updater.shared.setAutomatic(config.update.automatic)
        schedulePermissionTimer()
    }

    @MainActor private func handleMemoryPressure(_ level: MemoryPressureResponder.Level) {
        let label = level == .critical ? "critical" : "warning"
        Log.app.notice("收到系统内存压力信号：\(label, privacy: .public)，清理闲置缓存")
        _clipboard?.releaseIdleMemory()
        _fileSearch?.releaseIdleMemory()
        _translation?.releaseIdleMemory()
        if _fileSearch == nil && FileIndex.isSharedInstantiated {
            FileIndex.shared.releaseIdleMemory()
        }
        if ContentIndex.isSharedInstantiated {
            ContentIndex.shared.releaseSearchMemory()
        }
        _screenCapture?.releaseIdleMemory()
        CaptureMark.clearCaches()
        if DisplayScalingModel.isInstantiated {
            DisplayScalingModel.shared.releaseIdleCache()
        }
        if LocalModelController.isInstantiated {
            LocalModelController.shared.handleMemoryPressure(level)
        }
        PerformanceMonitor.shared.releaseIdleMemory()
        statusMenu?.releaseIdleMemory()
        statusTrioItem?.releaseIdleMemory()
        AppInfo.clearIconCache()
        malloc_zone_pressure_relief(nil, 0)
    }

    private func installLifecycleObservers() {
        guard lifecycleToken == nil else { return }
        MainActor.assumeIsolated {
            lifecycleToken = SystemLifecycleMonitor.shared.addObserver { [weak self] event in
                self?.handleLifecycleEvent(event)
            }
        }
    }

    private func handleLifecycleEvent(_ event: SystemLifecycleMonitor.Event) {
        switch event {
        case .willSleep:
            updateBackgroundTimers()
            MainActor.assumeIsolated {
                if ChargingManager.isInstantiated {
                    ChargingManager.shared.handleWillSleep()
                }
                _clipboard?.handleWillSleep()
                _screenCapture?.releaseIdleMemory()
                statusMenu?.releaseIdleMemory()
                statusTrioItem?.releaseIdleMemory()
                AppInfo.clearIconCache()
            }
        case .didWake:
            updateBackgroundTimers()
            eventTaps?.verifyActive()
            MainActor.assumeIsolated {
                if ChargingManager.isInstantiated {
                    ChargingManager.shared.handleDidWake()
                }
                _clipboard?.handleDidWake()
            }
        case .screensDidSleep, .sessionDidResignActive, .screenLocked:
            updateBackgroundTimers()
        case .screensDidWake, .sessionDidBecomeActive, .screenUnlocked:
            updateBackgroundTimers()
            eventTaps?.verifyActive()
        case .lowPowerModeChanged, .powerSourceChanged:
            break
        }
    }

    private func updateBackgroundTimers() {
        MainActor.assumeIsolated {
            if StatusTrioService.isInstantiated {
                StatusTrioService.shared.setPaused(timersPaused)
            }
        }
        if timersPaused {
            permissionTimer?.invalidate()
            permissionTimer = nil
            permissionTimerInterval = 0
        } else {
            if pollingEnabled {
                pollPermissions()
                schedulePermissionTimer()
            }
        }
    }

    // MARK: - 权限

    private func startEventTapsIfPossible() {
        state.refreshPermissions()
        logPermissionsIfChanged()
        if state.accessibilityGranted {
            let running = eventTaps.start()
            if running != state.eventTapRunning { state.eventTapRunning = running }
            logPermissionsIfChanged()
        }
        schedulePermissionTimer()
    }

    private var lastLoggedPermissions = ""

    /// 权限状态有变化时记一笔日志，方便排查“授权了但没生效”。
    private func logPermissionsIfChanged() {
        let summary = "辅助功能=\(state.accessibilityGranted) 输入监控=\(state.inputMonitoringGranted) "
            + "读取剪贴板=\(state.pasteboardAccess) 事件拦截=\(state.eventTapRunning)"
        guard summary != lastLoggedPermissions else { return }
        lastLoggedPermissions = summary
        Log.app.notice("权限状态：\(summary, privacy: .public)")
    }

    private var tapRetryTicks = 0

    /// 计算权限轮询间隔：授权引导中或设置窗打开且缺权限时 1 秒快速感知；
    /// 后台长期缺剪贴板权限降到 60 秒；一切正常且无弹窗时降到 300 秒进一步减少空转。
    static func permissionPollingInterval(
        allGood: Bool,
        clipboardNeedsPermission: Bool,
        settingsVisible: Bool,
        guideActive: Bool,
        selfTest: Bool,
        uptimeSinceLaunch: TimeInterval
    ) -> TimeInterval {
        if guideActive || selfTest { return 1 }
        if !allGood {
            return (settingsVisible || uptimeSinceLaunch < 120) ? 1 : 15
        }
        if clipboardNeedsPermission {
            return settingsVisible ? 1 : 60
        }
        return settingsVisible ? 60 : 300
    }

    /// 缺少必需权限或设置窗口打开等待授权时每秒轮询；常态降频到 60 秒省电。
    private func startPermissionPolling() {
        pollingEnabled = true
        schedulePermissionTimer()
    }

    private func schedulePermissionTimer() {
        guard pollingEnabled, !timersPaused else { return }
        let desired = Self.permissionPollingInterval(
            allGood: state.allGood,
            clipboardNeedsPermission: configStore.config.clipboard.enabled && state.pasteboardAccess != .allowed,
            settingsVisible: settingsWindow?.isVisible == true,
            guideActive: PermissionGuide.shared.isActive,
            selfTest: SelfTest.isRequested,
            uptimeSinceLaunch: ProcessInfo.processInfo.systemUptime - launchedAt
        )
        guard permissionTimer == nil || permissionTimerInterval != desired else { return }
        permissionTimer?.invalidate()
        permissionTimerInterval = desired
        let timer = Timer(timeInterval: desired, repeats: true) { [weak self] _ in
            self?.pollPermissions()
        }
        timer.tolerance = desired >= 300 ? 60 : (desired >= 60 ? 15 : (desired >= 10 ? 3 : 0.2))
        RunLoop.main.add(timer, forMode: .default)
        permissionTimer = timer
    }

    private func refreshPermissionsNow() {
        pollPermissions()
        schedulePermissionTimer()
    }

    private func pollPermissions() {
        let before = (state.accessibilityGranted, state.inputMonitoringGranted)
        state.refreshPermissions()

        let after = (state.accessibilityGranted, state.inputMonitoringGranted)
        if before != after {
            tapRetryTicks = 0
            startEventTapsIfPossible()
        } else if !state.eventTapRunning, after.0 {
            // 辅助功能已授予但事件拦截暂未拉起时退避重试，避免每秒空转刷日志
            tapRetryTicks += 1
            if tapRetryTicks >= 5 {
                tapRetryTicks = 0
                startEventTapsIfPossible()
            }
        } else {
            tapRetryTicks = 0
        }
        // macOS 27：刚开了“设备控制和数据访问”（不管是在引导里还是在系统弹窗里开的），
        // 输入监控要重启才生效，直接重启，不用用户再点
        if PermissionKind.accessibilityCoversInputMonitoring, !before.0, after.0, !after.1, !GuideTest.isRequested {
            PermissionGuide.shared.start([.inputMonitoring], state: state)
        }
        logPermissionsIfChanged()
        schedulePermissionTimer()
    }
}

/// 统一承接 macOS 右键「服务」菜单请求（文本翻译 + 压缩工作台）。
final class PrismKitServicesProvider: NSObject {
    static let shared = PrismKitServicesProvider()

    @MainActor
    private static var isFinderArchiveMenuEnabled: Bool {
        let archive = ConfigStore.shared.config.archive
        return archive.enabled && archive.finderContextMenuEnabled
    }

    @objc func translateSelectedText(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        TranslationServicesProvider.shared.translateSelectedText(pboard, userData: userData, error: error)
    }

    @objc func compressWithPrismKit(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = extractURLs(from: pboard)
        guard !urls.isEmpty else { return }
        performCompress(urls: urls)
    }

    @objc func extractWithPrismKit(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = extractURLs(from: pboard).filter {
            !ArchiveFormat.isExcludedSoftwareOrContainer($0)
                && ArchiveFormat.detect(from: $0).map { !$0.isDiskImage } == true
        }
        guard !urls.isEmpty else { return }
        performExtract(urls: urls)
    }

    @objc func openInArchiveWorkbench(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = extractURLs(from: pboard)
        guard !urls.isEmpty else { return }
        Task { @MainActor in
            guard Self.isFinderArchiveMenuEnabled else { return }
            ArchiveWindowController.shared.show(opening: urls)
        }
    }

    @MainActor
    func handleActionRequest(_ request: ArchiveActionRequest) {
        guard Self.isFinderArchiveMenuEnabled else { return }
        switch request.operation {
        case .compress:
            performCompress(urls: request.urls)
        case .extract:
            var standardArchives: [URL] = []
            var dmgURLs: [URL] = []
            for url in request.urls where !ArchiveFormat.isExcludedSoftwareOrContainer(url) {
                guard let fmt = ArchiveFormat.detect(from: url) else { continue }
                if fmt.isDiskImage {
                    dmgURLs.append(url)
                } else {
                    standardArchives.append(url)
                }
            }
            if !dmgURLs.isEmpty {
                ArchiveWindowController.shared.show(opening: dmgURLs)
            }
            if !standardArchives.isEmpty {
                performExtract(urls: standardArchives)
            }
        case .open:
            ArchiveWindowController.shared.show(opening: request.urls)
        }
    }

    func performCompress(urls: [URL]) {
        Task { @MainActor in
            guard Self.isFinderArchiveMenuEnabled else { return }
            EnhancementHUD.shared.show(symbol: "doc.zipper", text: L("正在后台打包…"), duration: 1.5)
            let result = await ArchiveController.shared.runSilentCompress(items: urls, preset: nil)
            switch result {
            case .success(let outputURL):
                EnhancementHUD.shared.show(
                    symbol: "checkmark.circle.fill",
                    text: String(format: L("已压缩：%@"), outputURL.lastPathComponent),
                    duration: 1.8
                )
            case .failure(let err):
                if case ArchiveEngineError.passwordRequired = err {
                    let cfg = ConfigStore.shared.config.archive
                    let preset = cfg.compressPresets.first { $0.id == cfg.defaultCompressPresetID }
                    ArchiveWindowController.shared.show(opening: urls, compressPreset: preset)
                    EnhancementHUD.shared.show(symbol: "lock.fill", text: L("加密预设请在工作台输入密码后打包"), duration: 2.2)
                } else {
                    EnhancementHUD.shared.show(symbol: "exclamationmark.triangle.fill", text: err.localizedDescription, duration: 2.2)
                }
            }
        }
    }

    func performExtract(urls: [URL]) {
        Task { @MainActor in
            guard Self.isFinderArchiveMenuEnabled else { return }
            for url in urls {
                let result = await ArchiveController.shared.runSilentExtract(archiveURL: url, preset: nil)
                switch result {
                case .success(let destDir):
                    EnhancementHUD.shared.show(
                        symbol: "checkmark.circle.fill",
                        text: String(format: L("已解压到：%@"), destDir.lastPathComponent),
                        duration: 1.8
                    )
                case .failure(let err):
                    if case ArchiveEngineError.passwordRequired = err {
                        ArchiveWindowController.shared.show(opening: [url])
                    } else if case ArchiveEngineError.softwareArchiveRequiresWorkbench = err {
                        ArchiveWindowController.shared.show(opening: [url])
                        EnhancementHUD.shared.show(symbol: "app.badge.checkmark", text: L("检测到应用安装包，已打开工作台引导安装"), duration: 2.2)
                    } else {
                        EnhancementHUD.shared.show(symbol: "exclamationmark.triangle.fill", text: err.localizedDescription, duration: 2.2)
                    }
                }
            }
        }
    }

    private func extractURLs(from pboard: NSPasteboard) -> [URL] {
        if let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return urls
        }
        if let paths = pboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        return []
    }
}
