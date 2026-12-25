#if canImport(IOUSBHost)
import Foundation
import IOKit
import IOUSBHost

/// A DJI RC's file-transfer interface over USB. Needs no driver and no helper app.
public final class USBTransport: MTPTransport {
    private static let dji = 0x2CA3

    private let interface: IOUSBHostInterface
    private let input: IOUSBHostPipe
    private let output: IOUSBHostPipe
    public let maxPacketSize: Int

    /// Opens the DJI controller that is plugged in.
    public init() throws {
        guard Self.isControllerPluggedIn else { throw ControllerError.notConnected }
        guard let service = Self.fileTransferInterface() else { throw ControllerError.notSharingFiles }
        defer { IOObjectRelease(service) }
        interface = try Self.open(service)

        let configuration = interface.configurationDescriptor, descriptor = interface.interfaceDescriptor
        var addresses: (input: Int, output: Int) = (0, 0), packet = 512
        var endpoint = IOUSBGetNextEndpointDescriptor(configuration, descriptor, nil)
        while let current = endpoint {
            if current.pointee.bmAttributes & 0x3 == 2 {  // bulk
                let address = Int(current.pointee.bEndpointAddress)
                if address & 0x80 != 0 { addresses.input = address } else { addresses.output = address }
                packet = Int(UInt16(littleEndian: current.pointee.wMaxPacketSize) & 0x7FF)
            }
            endpoint = IOUSBGetNextEndpointDescriptor(
                configuration, descriptor, UnsafeRawPointer(current).assumingMemoryBound(to: IOUSBDescriptorHeader.self))
        }
        guard addresses.input != 0, addresses.output != 0 else { throw ControllerError.notSharingFiles }
        input = try interface.copyPipe(withAddress: addresses.input)
        output = try interface.copyPipe(withAddress: addresses.output)
        maxPacketSize = packet
    }

    deinit { interface.destroy() }

    public func write(_ data: Data) throws {
        try request(output, NSMutableData(data: data))
    }

    public func read() throws -> Data {
        let buffer = NSMutableData(length: 512 * 1024)!
        let count = try request(input, buffer)
        return Data(referencing: buffer).prefix(count)
    }

    @discardableResult
    private func request(_ pipe: IOUSBHostPipe, _ data: NSMutableData) throws -> Int {
        var count = 0
        do {
            try pipe.__sendIORequest(with: data, bytesTransferred: &count, completionTimeout: 20)
        } catch let error as NSError {
            let gone = [kIOReturnNotResponding, kIOReturnNoDevice, kIOReturnAborted, kIOReturnNotAttached]
            throw gone.contains(IOReturn(truncatingIfNeeded: error.code)) ? ControllerError.unplugged : error
        }
        return count
    }

    /// macOS hands file-transfer interfaces to its own camera helper as soon as they appear.
    /// It restarts by itself, so stopping it leaves nothing broken.
    private static func open(_ service: io_service_t) throws -> IOUSBHostInterface {
        for attempt in 0..<5 {
            if let interface = try? IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil) {
                return interface
            }
            if attempt < 4 {
                let stop = Process()
                stop.executableURL = URL(filePath: "/usr/bin/killall")
                stop.arguments = ["-9", "ptpcamerad", "mscamerad-xpc"]
                stop.standardError = FileHandle.nullDevice
                try? stop.run()
                stop.waitUntilExit()
                usleep(150_000)
            }
        }
        throw ControllerError.busy
    }

    /// An RC 2 can also show up with Google's vendor ID and no file transfer. It still calls itself DJI.
    public static var isControllerPluggedIn: Bool {
        [["idVendor": dji], [kUSBHostDevicePropertyVendorString: "DJI"]].contains { (properties: [String: Any]) in
            let service = IOServiceGetMatchingService(kIOMainPortDefault, matching("IOUSBHostDevice", properties))
            defer { if service != 0 { IOObjectRelease(service) } }
            return service != 0
        }
    }

    /// USB matching finds nothing from a vendor ID alone, so this compares the properties instead.
    private static func matching(_ kind: String, _ properties: [String: Any]) -> CFDictionary {
        let match = IOServiceMatching(kind)! as NSMutableDictionary
        match[kIOPropertyMatchKey] = properties
        return match
    }

    /// Android marks the interface as a still-image device, or names it "MTP".
    private static func fileTransferInterface() -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching("IOUSBHostInterface", ["idVendor": dji]), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            let isStillImage = property("bInterfaceClass") as? Int == 6 && property("bInterfaceSubClass") as? Int == 1
            let name = property("USB Interface Name") as? String ?? property("kUSBString") as? String
            if isStillImage || name == "MTP" { return service }
            IOObjectRelease(service)
        }
        return nil
    }
}
#endif
