import Foundation
import IOKit
import IOUSBHost

/// The USB cable, using the phone's own File transfer mode.
final class MTPUSB: MTPTransport {
    private let interface: IOUSBHostInterface
    private let input: IOUSBHostPipe, output: IOUSBHostPipe, packet: Int
    /// A folder with thousands of files takes the phone a while to describe.
    private static let patience: TimeInterval = 30

    init(serial: String) throws {
        guard let service = Self.find(serial) else { throw MTPError.broken("not in File transfer mode") }
        defer { IOObjectRelease(service) }
        do {
            interface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
        } catch {
            throw ADBError.failed("Another app is using the phone. Quit apps such as Photos, Image Capture or Android File Transfer, then unplug the phone and plug it back in.")
        }
        do {
            let (i, o) = Self.endpoints(interface)
            guard let i, let o else { throw MTPError.broken("no endpoints") }
            input = try interface.copyPipe(withAddress: i)
            output = try interface.copyPipe(withAddress: o)
            packet = Int(output.descriptors.pointee.descriptor.wMaxPacketSize & 0x7FF)
        } catch { interface.destroy(); throw MTPError.broken("\(error)") }
    }

    private static func find(_ serial: String) -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            func value(_ key: String) -> String? {
                IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key as CFString, nil, IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? String
            }
            if USBPhone.Interface.isMTP(value("kUSBString") ?? ""), value("USB Serial Number") == serial { return entry }
            IOObjectRelease(entry)
        }
        return nil
    }

    /// The pair of bulk endpoints that belong to this interface.
    private static func endpoints(_ interface: IOUSBHostInterface) -> (Int?, Int?) {
        let c = interface.configurationDescriptor, number = interface.interfaceDescriptor.pointee.bInterfaceNumber
        let raw = [UInt8](UnsafeRawBufferPointer(start: c, count: Int(c.pointee.wTotalLength)))
        var at = 0, isMine = false, input: Int?, output: Int?
        while at + 1 < raw.count, raw[at] >= 2, at + Int(raw[at]) <= raw.count {
            let d = raw[at..<at + Int(raw[at])]
            if d[at + 1] == 4, d.count >= 9 { isMine = d[at + 2] == number && d[at + 3] == 0 }
            if d[at + 1] == 5, d.count >= 7, isMine, d[at + 3] & 3 == 2 {
                if d[at + 2] & 0x80 != 0 { input = Int(d[at + 2]) } else { output = Int(d[at + 2]) }
            }
            at += Int(raw[at])
        }
        return (input, output)
    }

    func write(_ data: Data) throws {
        var sent = 0
        do { try output.__sendIORequest(with: NSMutableData(data: data), bytesTransferred: &sent, completionTimeout: 10) }
        catch { throw MTPError.broken("\(error)") }
        guard sent == data.count else { throw MTPError.broken("request cut short") }
    }

    func endWrite(total: Int) throws {
        guard total % packet == 0 else { return }
        var sent = 0
        do { try output.__sendIORequest(with: nil, bytesTransferred: &sent, completionTimeout: 10) }
        catch { throw MTPError.broken("\(error)") }
    }

    func read() throws -> Data {
        let buffer = NSMutableData(length: 1 << 20)!
        var got = 0
        do { try input.__sendIORequest(with: buffer, bytesTransferred: &got, completionTimeout: Self.patience) }
        catch { throw MTPError.broken("\(error)") }
        return Data(bytes: buffer.bytes, count: got)
    }

    func close() { interface.destroy() }
}
