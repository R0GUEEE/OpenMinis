import Foundation

/// Boots the shared Shell Container kernel on demand, for callers that run
/// guest commands outside the terminal, chat, or SSH paths (Settings probes
/// and installs). Never installs a rootfs: starting a command must not
/// download one behind the user's back.
///
/// Also installs the fakefs change tracker and the per-session path router
/// once per process, the same way the SSH server does. Whichever boot path
/// runs first must do it, or sync and /var/minis routing are silently
/// missing for the whole session.
enum ShellContainerBoot {
    nonisolated(unsafe) private static var hooksInstalled = false

    nonisolated static func ensureBooted() throws {
        guard RootfsManager.shared.isInstalled else {
            throw NSError(domain: "ShellContainer", code: -20, userInfo: [
                NSLocalizedDescriptionKey: AppLocalized("The Shell Container is not installed yet. Install it from Rootfs Management first.")
            ])
        }
        if !ISHKernel.shared.isBooted {
            let rootPath = RootfsManager.shared.bootRootPath.path
            let error = ISHKernel.shared.boot(withRootPath: rootPath)
            if error < 0 {
                throw NSError(domain: "ShellContainer", code: Int(error), userInfo: [
                    NSLocalizedDescriptionKey: AppLocalized("The Shell Container failed to boot (code \(error)).")
                ])
            }
            RootfsManager.shared.recordBootedRootPath(rootPath)
        }
        if !hooksInstalled {
            hooksInstalled = true
            installSessionFileChangeTracker(kernel: ISHKernel.shared)
            MinisFsRouter.shared.installHook()
        }
    }
}
