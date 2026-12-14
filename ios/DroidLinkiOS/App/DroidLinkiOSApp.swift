// Built with DroidLink by Vaibhav Tripathi.

import BackgroundTasks
import DroidLinkCore
import SwiftUI

@main
public struct DroidLinkiOSApp: App {
    @StateObject private var connectionManager = IOSConnectionManager()
    @Environment(\.scenePhase) private var scenePhase

    public init() {
        IOSPhotoBackupService.registerBackgroundTask()
    }

    public var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(connectionManager)
                .tint(DroidLinkTheme.cobalt)
                .onAppear {
                    connectionManager.bootstrap()
                }
                .onOpenURL { url in
                    connectionManager.handleDeepLink(url)
                }
                .onChange(of: scenePhase) { newPhase in
                    switch newPhase {
                    case .active:
                        connectionManager.handleAppDidBecomeActive()
                    case .background:
                        connectionManager.photoBackup.scheduleNextBackgroundBackupIfEnabled()
                    default:
                        break
                    }
                }
        }
    }
}
