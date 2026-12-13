import CoreMediaIO
import Foundation

let providerSource = DroidLinkCameraProviderSource(clientQueue: nil)
CMIOExtensionProvider.startService(provider: providerSource.provider)
CFRunLoopRun()
