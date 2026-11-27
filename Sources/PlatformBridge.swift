#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#elseif canImport(UIKit)
import UIKit
import os
typealias PlatformImage = UIImage
#endif
import CoreGraphics
import Metal

extension GPU {
    func canAllocateTexture(bytes: UInt64) -> Bool {
        #if os(macOS)
        let budget = device.recommendedMaxWorkingSetSize
        let used = UInt64(device.currentAllocatedSize)
        return budget == 0 || (used < budget && bytes <= budget - used)
        #elseif os(iOS)
        let avail = UInt64(os_proc_available_memory())
        return avail == 0 || bytes <= avail
        #else
        return true
        #endif
    }

    var opacityBackdropBudgetBytes: Int {
        #if os(macOS)
        return min(64 * 1024 * 1024, Int(device.recommendedMaxWorkingSetSize / 128))
        #elseif os(iOS)
        return min(32 * 1024 * 1024, max(8 * 1024 * 1024, Int(os_proc_available_memory() / 16)))
        #else
        return 32 * 1024 * 1024
        #endif
    }
}
