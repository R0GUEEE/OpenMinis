//
//  ISHTerminalView.swift
//  MinisApp
//
//  Terminal view for iSH shell interaction
//

import SwiftUI
import UIKit

/// Everything the terminal can present. One `.sheet(item:)` serves them all;
/// see `activeSheet`.
enum TerminalSheet: Identifiable {
    case fileBrowser
    case rootfsManagement
    case palette
    case link(URL)
    case share(URL)
    case ask(MinisTerminalAsk)

    var id: String {
        switch self {
        case .fileBrowser: return "fileBrowser"
        case .rootfsManagement: return "rootfsManagement"
        case .palette: return "palette"
        case .link(let url): return "link:\(url.absoluteString)"
        case .share(let url): return "share:\(url.path)"
        case .ask(let ask): return "ask:\(ask.id)"
        }
    }
}

struct ISHTerminalView: View {
    var sessionId: String? = nil
    var showCloseButton: Bool = false
    var initCommand: String? = nil

    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = ISHTerminalViewModel()
    /// Status/progress/attention the guest asked for, and the requests that
    /// need this view on screen (share, ask, system URL).
    @StateObject private var terminalHost = MinisTerminalHost.shared
    @State private var ctrlActive = false
    /// [T-terminal-alt-key] Sticky Alt: the next key is sent ESC-prefixed.
    @State private var altActive = false
    @State private var keyboardActive = true
    /// Terminal text size, shared with the pinch gesture and toolbar.
    @AppStorage("terminal.fontSize") private var terminalFontSize: Double = 12
    /// Palette choice; changing it rebuilds only the canvas, not the shell.
    @AppStorage(TerminalTheme.defaultsKey) private var terminalTheme = TerminalTheme.midnight.rawValue
    @State private var scrollOffset = 0
    @State private var scrollToBottomToken = 0
    /// Whether the software keyboard is currently visible (separate from first
    /// responder state). On Mac Catalyst or iPad with external keyboard, the
    /// software keyboard can be hidden while the input view remains first
    /// responder and continues to receive hardware key events.
    @State private var softwareKeyboardVisible = false
    /// One sheet at a time. SwiftUI only reliably presents a single `.sheet`
    /// per view, so the file browser, rootfs manager, link preview, share
    /// sheet and script question all go through this one item.
    @State private var activeSheet: TerminalSheet?
    /// Track whether a sheet is presented so we can resign first responder
    /// and stop fighting with text fields inside the sheet.
    private var isSheetPresented: Bool { activeSheet != nil }

    // MARK: - Transcript

    /// "terminal-2026-11-29-1045.txt" — sortable, and obviously from here.
    private func transcriptFileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "terminal-\(formatter.string(from: Date())).txt"
    }

    private func copyTranscript() {
        let text = viewModel.emulator.transcript()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            terminalHost.flash(AppLocalized("The terminal is empty"))
            return
        }
        UIPasteboard.general.string = text
        terminalHost.flash(AppLocalized("Transcript copied"))
    }

    /// Writes the transcript into /var/minis/shared so the app, the Files app
    /// and the agent can all see it. Returns nil when the write fails, which
    /// the caller reports rather than opening an empty share sheet.
    private func writeTranscript() -> URL? {
        let text = viewModel.emulator.transcript()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            terminalHost.flash(AppLocalized("The terminal is empty"))
            return nil
        }
        let directory = AIChatViewModel.minisAppGroupRoot.appendingPathComponent("shared", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(transcriptFileName())
            try text.write(to: file, atomically: true, encoding: .utf8)
            return file
        } catch {
            terminalHost.flash(AppLocalized("Could not save the transcript"))
            return nil
        }
    }

    private func saveTranscript() {
        guard let file = writeTranscript() else { return }
        terminalHost.flash(AppLocalized("Saved to shared/\(file.lastPathComponent)"))
    }

    private func shareTranscript() {
        guard let file = writeTranscript() else { return }
        activeSheet = .share(file)
    }

    /// Clamp a step of the toolbar text-size control to the supported range.
    private func adjustFontSize(by delta: Double) {
        let next = terminalFontSize + delta
        terminalFontSize = Double(min(max(next, Double(TerminalCellMetrics.minFontSize)),
                                      Double(TerminalCellMetrics.maxFontSize)))
    }

    var body: some View {
        ZStack {
            TerminalCanvasView(
                emulator: viewModel.emulator,
                onResize: { cols, rows in
                    viewModel.handleResize(cols: cols, rows: rows)
                },
                onPaste: { data in
                    viewModel.sendInput(data)
                },
                onTap: {
                    // Toggle the keyboard. Mirrors TerminalKeyboardAccessory's
                    // Show/Hide button: if visible, hide; if hidden but input
                    // view is still first responder (external keyboard / user
                    // swiped it away), toggle off-then-on to force a fresh
                    // becomeFirstResponder cycle; otherwise just activate.
                    if softwareKeyboardVisible {
                        keyboardActive = false
                    } else if keyboardActive {
                        keyboardActive = false
                        DispatchQueue.main.async { keyboardActive = true }
                    } else {
                        keyboardActive = true
                    }
                },
                onDoubleTap: {
                    viewModel.sendInput(Data([0x09]))
                },
                onFontSizeChange: { size in
                    terminalFontSize = Double(size)
                },
                scrollToBottomToken: scrollToBottomToken,
                onScrollOffsetChange: { scrollOffset = $0 }
            )
            // Theme and point size rebuild the UIKit renderer, but the emulator
            // and the running shell survive the identity change.
            .id("\(terminalFontSize)-\(terminalTheme)")

            // Invisible keyboard input capture
            TerminalInputView(
                onInput: { data in viewModel.sendInput(data) },
                applicationCursorKeys: viewModel.emulator.applicationCursorKeys,
                isActive: $keyboardActive,
                ctrlActive: $ctrlActive,
                altActive: $altActive,
                isTerminalVisible: !isSheetPresented
            )
            .frame(width: 1, height: 1)
            .opacity(0)
        }
        // Terminal fills the full screen — keyboard floats on top.
        // This prevents bounds changes from triggering terminal resize (SIGWINCH).
        .ignoresSafeArea(.keyboard)
        // Accessory bar is pinned above the keyboard via safeAreaInset.
        // It moves with the keyboard but does NOT affect the terminal's frame.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                MinisTerminalStatusStrip(
                    host: terminalHost,
                    scrollOffset: scrollOffset,
                    onJumpToBottom: { scrollToBottomToken += 1 }
                )
                TerminalKeyboardAccessory(
                    onInput: { data in viewModel.sendInput(data) },
                    ctrlActive: $ctrlActive,
                    altActive: $altActive,
                    onShowFileBrowser: { activeSheet = .fileBrowser },
                    onShowRootfsManagement: { activeSheet = .rootfsManagement },
                    onShowPalette: { activeSheet = .palette },
                    keyboardActive: $keyboardActive,
                    softwareKeyboardVisible: softwareKeyboardVisible,
                    onPaste: {
                        guard let text = UIPasteboard.general.string, !text.isEmpty,
                              let data = text.data(using: .utf8) else { return }
                        viewModel.sendInput(data)
                    }
                )
            }
        }
        .background(Color(TerminalPalette.defaultBackground))
        .navigationTitle("Minis Shell")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showCloseButton {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                // One menu instead of a row of glyphs: the screen belongs to
                // the terminal, and text size was the only thing there that
                // anyone reaches for mid-command.
                Menu {
                    Button {
                        activeSheet = .palette
                    } label: {
                        Label(AppLocalized("Insert Command…"), systemImage: "text.insert")
                    }

                    Section {
                        Button {
                            copyTranscript()
                        } label: {
                            Label(AppLocalized("Copy Transcript"), systemImage: "doc.on.doc")
                        }
                        Button {
                            shareTranscript()
                        } label: {
                            Label(AppLocalized("Share Transcript…"), systemImage: "square.and.arrow.up")
                        }
                        Button {
                            saveTranscript()
                        } label: {
                            Label(AppLocalized("Save Transcript to Shared"), systemImage: "folder.badge.plus")
                        }
                    }

                    Section {
                        Picker(selection: $terminalTheme) {
                            ForEach(TerminalTheme.allCases) { theme in
                                Text(theme.title).tag(theme.rawValue)
                            }
                        } label: {
                            Label(AppLocalized("Terminal Theme"), systemImage: "circle.lefthalf.filled")
                        }
                    }

                    Section {
                        Button {
                            adjustFontSize(by: 1)
                        } label: {
                            Label(AppLocalized("Increase Text Size"), systemImage: "textformat.size.larger")
                        }
                        .keyboardShortcut("+", modifiers: .command)
                        Button {
                            adjustFontSize(by: -1)
                        } label: {
                            Label(AppLocalized("Decrease Text Size"), systemImage: "textformat.size.smaller")
                        }
                        .keyboardShortcut("-", modifiers: .command)
                        Button {
                            terminalFontSize = Double(TerminalCellMetrics.defaultFontSize)
                        } label: {
                            Label(AppLocalized("Default Text Size"), systemImage: "textformat.size")
                        }
                    }

                    Section {
                        Button(role: .destructive) {
                            viewModel.clearScreen()
                        } label: {
                            Label(AppLocalized("Clear Screen"), systemImage: "paintbrush")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(AppLocalized("Terminal actions"))
            }
        }
        .onAppear {
            viewModel.startShell(sessionId: sessionId, initCommand: initCommand)
            // Claim the broker so AIChatView (which sits beneath our
            // fullScreenCover) stops presenting web URLs on top — otherwise
            // its .sheet(item: $safariURL) tries to present while the
            // fullScreenCover is up, SwiftUI dismisses the terminal to make
            // room for the sheet, and the user sees "terminal closes,
            // browser opens, loading forever". Cleared in .onDisappear.
            MinisOpenURLBroker.shared.terminalVisible = true
            terminalHost.attach(viewModel.emulator)
            viewModel.emulator.refreshHistoryLimit()
        }
        // Keep the scrollback inside the memory the device can spare. Losing
        // the app to a memory kill loses the shell and its jobs; losing a few
        // hundred lines does not.
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            viewModel.emulator.refreshHistoryLimit(memoryWarning: true)
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.didBecomeActiveNotification)) { _ in
            viewModel.emulator.refreshHistoryLimit()
        }
        .onDisappear {
            MinisOpenURLBroker.shared.terminalVisible = false
            terminalHost.detach(viewModel.emulator)
        }
        // Requests a script made that need a presenter: the share sheet for a
        // file it wrote, a chooser for `minis-ask`, or the system handler for
        // a non-web URL. All three come back empty once handled.
        .onReceive(terminalHost.$pendingShare.compactMap { $0 }) { url in
            activeSheet = .share(url)
            terminalHost.pendingShare = nil
        }
        .onReceive(terminalHost.$pendingSystemURL.compactMap { $0 }) { url in
            terminalHost.pendingSystemURL = nil
            UIApplication.shared.open(url)
        }
        .onReceive(terminalHost.$pendingAsk.compactMap { $0 }) { ask in
            activeSheet = .ask(ask)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            TerminalRedrawLog.log("keyboardWillShow endFrame=\(end) active=\(keyboardActive)")
            softwareKeyboardVisible = true
            if !isSheetPresented {
                keyboardActive = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            TerminalRedrawLog.log("keyboardWillHide active=\(keyboardActive)")
            softwareKeyboardVisible = false
            // Do NOT set keyboardActive = false here. On Mac Catalyst and
            // iPad with external keyboard, the software keyboard is hidden
            // but the TerminalKeyInputView must remain first responder to
            // receive hardware key events. Resigning first responder here
            // would break all keyboard input for interactive programs like
            // `gh auth login`, `read`, vim, etc.
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if !isSheetPresented {
                keyboardActive = true
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .fileBrowser:
                NavigationStack { FileBrowserView() }
            case .rootfsManagement:
                NavigationStack { RootfsManagementView() }
            case .palette:
                TerminalCommandPalette { text in
                    // Inserted, never run: a mis-tap must not execute.
                    viewModel.sendInput(Data(text.utf8))
                }
            case .link(let url):
                MinisLinkPreviewView(url: url, browserPool: nil)
            case .share(let url):
                MinisShareSheet(url: url)
            case .ask(let ask):
                MinisTerminalAskSheet(ask: ask) { answer in
                    activeSheet = nil
                    // The answer goes out on the TTY's output queue, which the
                    // waiting helper reads as its stdin. It is never typed
                    // into the prompt: that is the user's line, not ours.
                    if let answer {
                        terminalHost.answer(ask, with: answer)
                    } else {
                        terminalHost.dismiss(ask)
                    }
                }
            }
        }
        // In-app WKWebView preview for URLs emitted by `minis-open` via
        // the OSC 1337 MinisOpenURL marker. `TerminalEmulator` parses the
        // marker and forwards the URL through `MinisOpenURLBroker`.
        // `.dropFirst()` skips the broker's current value on first attach
        // so a stale URL from an earlier session isn't re-presented.
        .onReceive(MinisOpenURLBroker.shared.$pendingURL.dropFirst().compactMap { $0 }) { url in
            // Only web schemes are routed here — minis:// resource
            // previews need AIChatView's `handleMinisURLTap` and aren't
            // reachable from the standalone terminal. Consume either way
            // so the broker doesn't leak a stale pendingURL back to chat
            // on next attach.
            guard MinisOpenURLBroker.isWebScheme(url.scheme) else {
                MinisOpenURLBroker.shared.consume()
                return
            }
            // Re-presenting the URL already on screen would reload it, so a
            // broker value that matches the open preview is only consumed.
            var alreadyShown = false
            if case .link(let current)? = activeSheet {
                alreadyShown = current.absoluteString == url.absoluteString
            }
            if !alreadyShown { activeSheet = .link(url) }
            MinisOpenURLBroker.shared.consume()
        }
    }
}

// MARK: - View Model

class ISHTerminalViewModel: ObservableObject {
    let emulator = TerminalEmulator()
    private let logger = AppLogger(category: "ISHTerminalViewModel")

    private var isShellStarted = false

    /// Monotonic token used to detect whether the currently installed global
    /// outputCallback still belongs to this VM instance. See `installedCallbackGeneration`.
    private static var generationCounter: Int = 0
    private static let generationLock = NSLock()
    private static var currentOwnerGeneration: Int = 0
    /// The generation this VM installed when it last called setupOutputCallback.
    /// Used by deinit to avoid clobbering a newer VM's callback during async teardown.
    private var myGeneration: Int = 0

    init() {
        // NOTE: Do NOT install outputCallback here. On iOS 16, SwiftUI may init
        // a provisional @StateObject that it later discards (e.g. during a
        // fullScreenCover body re-evaluation). If we captured self in the C
        // callback here, the captured [weak self] goes nil once SwiftUI drops
        // the provisional VM, and all TTY output is silently discarded — the
        // terminal stays black forever. Install from startShell() (onAppear)
        // instead, by which point @StateObject has committed to storage.
    }

    deinit {
        // Only clear the global callback if WE are the current owner. A newer
        // VM may have taken ownership already — in that case clearing it would
        // strand the new VM with no callback and cause the "second open hangs"
        // bug. Swift ARC runs deinit asynchronously, so it is common for an
        // old VM's deinit to land AFTER a new VM has already installed its
        // own callback in startShell().
        Self.generationLock.lock()
        let owner = Self.currentOwnerGeneration
        Self.generationLock.unlock()
        if owner == myGeneration && myGeneration != 0 {
            ISHKernel.shared.outputCallback = nil
        }
    }

    private func setupOutputCallback() {
        // Capture the emulator strongly — NOT self. The closure stays valid
        // independent of VM lifetime; deinit clears it only if we still own
        // the global slot.
        let emulator = self.emulator
        Self.generationLock.lock()
        Self.generationCounter += 1
        let gen = Self.generationCounter
        Self.currentOwnerGeneration = gen
        Self.generationLock.unlock()
        myGeneration = gen

        // Coalesce TTY output bursts. ISHKernel fires outputCallback thousands
        // of times per millisecond with tiny (4–24 byte) chunks during commands
        // like `ls`. Dispatching each chunk to the main queue floods it and
        // starves touch/keyboard events. Instead: append to a pending buffer
        // under a lock, and schedule a single main.async only on the
        // empty→non-empty transition. The main block drains whatever has
        // accumulated by the time it runs — typically the entire burst.
        let pendingLock = NSLock()
        var pendingData = Data()
        ISHKernel.shared.outputCallback = { (data: Data) in
            pendingLock.lock()
            let wasEmpty = pendingData.isEmpty
            pendingData.append(data)
            pendingLock.unlock()
            guard wasEmpty else { return }
            DispatchQueue.main.async {
                pendingLock.lock()
                let drained = pendingData
                pendingData.removeAll(keepingCapacity: true)
                pendingLock.unlock()
                guard !drained.isEmpty else { return }
                emulator.feed(drained)
            }
        }
        // Wire up the terminal → TTY response path so the emulator can reply
        // to queries like DSR (ESC[6n → ESC[row;colR). Without this, programs
        // that query cursor position (e.g. Go's survey library used by gh) will
        // block forever waiting for the response.
        emulator.onResponse = { [weak self] data in
            self?.sendInput(data)
        }
    }

    func startShell(sessionId: String? = nil, initCommand: String? = nil) {
        // Always (re)install the output callback first. This is safe to call
        // multiple times — each call overwrites the previous global closure.
        // Doing it here instead of in init() avoids the iOS 16 @StateObject
        // churn problem where a provisional VM installs a callback that
        // immediately becomes orphaned when SwiftUI discards the VM.
        setupOutputCallback()

        guard !isShellStarted else { return }
        isShellStarted = true

        let totalStart = CFAbsoluteTimeGetCurrent()
        var stepStart = totalStart

        // [T-rootfs-reset-terminal-crash] If the rootfs was reset while the
        // kernel was already booted this session, the kernel's fakefs is mounted
        // against a deleted data/ + meta.db tree. It cannot be re-mounted or
        // un-booted in-process (become_first_process() is irreversible), so
        // reusing it here — the isBooted branch below skips install+boot — drives
        // executeCommand against freed/deleted state and crashes. Refuse to start
        // and tell the user to relaunch, which triggers a fresh install+boot.
        if ISHKernel.shared.isBooted && RootfsManager.shared.didResetWhileBooted {
            isShellStarted = false
            logger.warning("[StartShell] rootfs was reset this session; refusing to reuse stale kernel mount")
            let msg = "\r\n" + AppLocalized("The Linux environment was reset. Please restart the app to reinstall it before using the terminal.") + "\r\n"
            if let data = msg.data(using: .utf8) {
                emulator.feed(data)
            }
            return
        }

        // Boot kernel if needed
        if !ISHKernel.shared.isBooted {
            do {
                stepStart = CFAbsoluteTimeGetCurrent()
                try RootfsManager.shared.installIfNeeded()
                logger.info("[StartShell] installIfNeeded: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")
            } catch {
                let msg = "Failed to install rootfs: \(error.localizedDescription)\r\n"
                if let data = msg.data(using: .utf8) {
                    emulator.feed(data)
                }
                return
            }

            stepStart = CFAbsoluteTimeGetCurrent()
            // [T-linuxkit-installer] Boots the selected image; if no image
            // was selected, this resolves to the legacy bundled rootfs.
            let rootPath = RootfsManager.shared.bootRootPath.path
            let err = ISHKernel.shared.boot(withRootPath: rootPath)
            logger.info("[StartShell] boot: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")
            if err < 0 {
                let msg = "Failed to boot kernel: \(err)\r\n"
                if let data = msg.data(using: .utf8) {
                    emulator.feed(data)
                }
                return
            }
            RootfsManager.shared.recordBootedRootPath(rootPath)
        } else {
            logger.info("[StartShell] kernel already booted, skipping install+boot")
        }

        stepStart = CFAbsoluteTimeGetCurrent()
        RootfsManager.shared.applyDefaultMountOverlay()
        logger.info("[StartShell] applyDefaultMountOverlay: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")

        Task { @MainActor in MirrorSpeedTestViewModel.shared.autoDetectOnceIfNeeded() }

        // Mount /var/minis/* for this session BEFORE starting the shell — the
        // shell must see the mounts — but do it ASYNCHRONOUSLY.
        //
        // [T-terminal-mount-watchdog-crash] This used to block the main thread
        // on a DispatchSemaphore until the mount finished. `mountForSession` is
        // isolated to the `ISHExecutionCoordinator` actor and ends up taking
        // iSH's global `pids_lock`, so any guest process holding that lock
        // stalls the wait — and this runs from `.onAppear`, inside a
        // CATransaction commit. Field crash 2026-08-23 20:11: one hung
        // `ssh` left a parent in `do_wait` re-acquiring `pids_lock` every
        // second, `startShell` never got past this line, and the scene-update
        // watchdog killed the app after 10s (0x8BADF00D, 9% CPU — pure block,
        // not a busy loop).
        //
        // Nothing about this needs the main thread to wait. Returning lets the
        // frame commit; the rest of the startup resumes on the main actor once
        // the mount lands. If the kernel is wedged the terminal simply does not
        // open — which is a bad screen, not a terminated app.
        if let sid = sessionId {
            let mountStart = CFAbsoluteTimeGetCurrent()
            logger.info("[StartShell] mountForSession dispatched (async) for \(sid)")
            Task.detached { [weak self] in
                await ISHExecutionCoordinator.shared.mountForSession(sid)
                await MainActor.run {
                    guard let self else { return }
                    self.logger.info("[StartShell] mountForSession: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - mountStart) * 1000))ms")
                    self.finishStartShell(totalStart: totalStart,
                                          sessionId: sessionId,
                                          initCommand: initCommand)
                }
            }
            return
        }

        finishStartShell(totalStart: totalStart, sessionId: sessionId, initCommand: initCommand)
    }

    /// The half of `startShell` that must run AFTER the session mount is in
    /// place: env vars, the login shell itself, and the initial input.
    ///
    /// [T-terminal-mount-watchdog-crash] Split out so the mount can be awaited
    /// instead of blocked on.
    ///
    /// Callers must be on the main thread: both entry points satisfy that —
    /// `startShell` runs from `.onAppear`, and the async path hops through
    /// `MainActor.run` first. Not annotated `@MainActor` because the enclosing
    /// class is not, and annotating just this method would make the
    /// synchronous call from `startShell` illegal.
    private func finishStartShell(totalStart: CFAbsoluteTime,
                                  sessionId: String?,
                                  initCommand: String?) {
        var stepStart = CFAbsoluteTimeGetCurrent()

        // Inject user-defined environment variables
        stepStart = CFAbsoluteTimeGetCurrent()
        let customEnv = EnvVarStore.shared.allAsDict()
        // [T-envvar-disable] Always assign, even when empty. With the old
        // `if !customEnv.isEmpty` guard, deleting or disabling the last
        // variable left the kernel holding the previous environment, so the
        // next terminal still received the variables the user turned off.
        ISHKernel.shared.customEnvironment = customEnv
        logger.info("[StartShell] envVars: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms (\(customEnv.count) vars)")

        // Start shell
        stepStart = CFAbsoluteTimeGetCurrent()
        // Start as login shell (-l) so /etc/profile and /etc/profile.d/*.sh
        // are sourced, enabling command history and line editing.
        let err = ISHKernel.shared.executeCommand(["/bin/sh", "-l"])
        logger.info("[StartShell] executeCommand(/bin/sh -l): \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - stepStart) * 1000))ms")
        if err < 0 {
            let msg = "Failed to start shell: \(err)\r\n"
            if let data = msg.data(using: .utf8) {
                emulator.feed(data)
            }
            return
        }

        logger.info("[StartShell] TOTAL: \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - totalStart) * 1000))ms (sessionId=\(sessionId ?? "nil"))")

        // If opened from a session, cd to the session's shared directory
        if sessionId != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if let data = "cd /var/minis && clear\n".data(using: .utf8) {
                    self?.sendInput(data)
                }
                // Pre-fill init command (without newline) so the user can review before pressing Enter
                if let cmd = initCommand, !cmd.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        if let data = cmd.data(using: .utf8) {
                            self?.sendInput(data)
                        }
                    }
                }
            }
        } else if let cmd = initCommand, !cmd.isEmpty {
            // Pre-fill init command (without newline) after shell starts
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if let data = cmd.data(using: .utf8) {
                    self?.sendInput(data)
                }
            }
        }
    }

    /// Serial queue for sending input to the kernel TTY.
    /// tty_input() acquires a pthread mutex that can block when the kernel is busy,
    /// so we must never call it on the main thread.
    private let inputQueue = DispatchQueue(label: "com.openminis.terminal.input")

    func sendInput(_ data: Data) {
        let tEnq = TerminalRedrawLog.nowMs()
        let size = data.count
        inputQueue.async {
            let tDeq = TerminalRedrawLog.nowMs()
            ISHKernel.shared.sendInput(data)
            let tWrite = TerminalRedrawLog.nowMs()
            TerminalRedrawLog.log(String(format: "sendInput bytes=%d enq->deq=%.1fms write=%.1fms",
                size, tDeq - tEnq, tWrite - tDeq))
        }
    }

    func clearScreen() {
        // Send "clear" command to the shell so it redraws the prompt
        if let data = "clear\n".data(using: .utf8) {
            sendInput(data)
        }
        // Clear scrollback buffer for a completely fresh view
        emulator.activeBuffer.clearScrollback()
    }

    func handleResize(cols: Int, rows: Int) {
        emulator.resize(cols: cols, rows: rows)
        ISHKernel.shared.setTerminalSize(Int32(cols), rows: Int32(rows))
    }
}

// MARK: - Quick Command Button

struct QuickCommandButton: View {
    let label: String
    let icon: String
    var isActive: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption)
                Text(label)
                    .font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isActive ? Color.blue : Color(white: 0.25))
            .foregroundColor(isActive ? .white : .green)
            .cornerRadius(6)
        }
    }
}

#Preview {
    NavigationStack {
        ISHTerminalView()
    }
}
