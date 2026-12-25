import Foundation

/// The part of the Media Transfer Protocol needed to list, read, delete and add files.
final class MTPSession {
    struct Object {
        let handle: UInt32
        let name: String
        let isFolder: Bool
        let size: Int
        let modified: Date?
    }

    private enum Operation: UInt16 {
        case openSession = 0x1002, closeSession = 0x1003, storageIDs = 0x1004, objectHandles = 0x1007
        case objectInfo = 0x1008, object = 0x1009, delete = 0x100B, sendObjectInfo = 0x100C, sendObject = 0x100D
    }
    private enum Kind: UInt16 { case command = 1, data, response, event }

    private static let ok: UInt16 = 0x2001
    private static let sessionAlreadyOpen: UInt16 = 0x201E
    private static let folder: UInt16 = 0x3001
    private static let undefined: UInt16 = 0x3000
    static let root: UInt32 = 0xFFFF_FFFF

    private let transport: any BulkTransport
    private var transaction: UInt32 = 0
    /// Bytes that arrived after the container being read.
    private var pending = Data()

    init(_ transport: any BulkTransport) throws {
        self.transport = transport
        do {
            try run(.openSession, [1])
        } catch ControllerError.refused(Self.sessionAlreadyOpen) {
            // A session left behind by another app. Close it and start clean.
            try run(.closeSession)
            transaction = 0
            try run(.openSession, [1])
        }
    }

    func close() { _ = try? run(.closeSession) }

    func storages() throws -> [UInt32] { try list(run(.storageIDs)) }

    func children(of parent: UInt32, in storage: UInt32) throws -> [Object] {
        try list(run(.objectHandles, [storage, 0, parent])).map { handle in
            let info = ByteReader(try run(.objectInfo, [handle]))
            guard let format = info.uint16(4), let size = info.uint32(8), let name = info.mtpString(52) else {
                throw ControllerError.unexpectedReply
            }
            let created = info.mtpString(name.end)
            let modified = created.flatMap { info.mtpString($0.end) }
            return Object(handle: handle, name: name.text, isFolder: format == Self.folder, size: Int(size),
                          modified: modified.flatMap { Self.date($0.text) })
        }
    }

    /// The first storage that has this folder, and the folder.
    func folder(_ path: [String]) throws -> (storage: UInt32, handle: UInt32)? {
        for storage in try storages() {
            var parent: UInt32? = Self.root
            for name in path {
                guard let here = parent else { break }
                parent = try children(of: here, in: storage).first { $0.isFolder && $0.name == name }?.handle
            }
            if let parent { return (storage, parent) }
        }
        return nil
    }

    func read(_ object: Object) throws -> Data { try run(.object, [object.handle]) }

    func delete(_ object: Object) throws { try run(.delete, [object.handle, 0]) }

    func add(_ data: Data, named name: String, to parent: UInt32, in storage: UInt32) throws {
        try announce(name, Self.undefined, size: data.count, in: parent, storage)
        try run(.sendObject, sending: data)
    }

    /// Leaves a file in a folder, in place of any it has with that name, and reads it back.
    func put(_ data: Data, named name: String, in folder: UInt32, _ storage: UInt32) throws {
        let old = try children(of: folder, in: storage).filter { !$0.isFolder && $0.name == name }
        if old.count == 1, old[0].size == data.count, try read(old[0]) == data { return }
        for file in old { try delete(file) }
        try add(data, named: name, to: folder, in: storage)
        guard let written = try children(of: folder, in: storage).first(where: { $0.name == name }),
              try read(written) == data else { throw ControllerError.copyDamaged(name) }
    }

    /// The folder with this name in another one, made if it isn't there.
    func folder(named name: String, in parent: UInt32, _ storage: UInt32) throws -> UInt32 {
        func find() throws -> UInt32? { try children(of: parent, in: storage).first { $0.isFolder && $0.name == name }?.handle }
        if let folder = try find() { return folder }
        try announce(name, Self.folder, size: 0, in: parent, storage)
        guard let made = try find() else { throw ControllerError.copyDamaged(name) }
        return made
    }

    /// Says what comes next. That alone makes a folder.
    private func announce(_ name: String, _ format: UInt16, size: Int, in parent: UInt32, _ storage: UInt32) throws {
        var info = Data()
        info.append(little: storage)
        info.append(little: format)
        info.append(little: UInt16(0))            // protection
        info.append(little: UInt32(size))
        info += Data(count: 26)                   // thumbnail and image sizes
        info.append(little: parent)
        info.append(little: UInt16(format == Self.folder ? 1 : 0))
        info += Data(count: 8)                    // the rest of the folder kind, and a sequence number
        info.append(UInt8(name.utf16.count + 1))
        for unit in name.utf16 + [0] { info.append(little: unit) }
        info += Data(count: 3)                    // no dates or keywords
        try run(.sendObjectInfo, [storage, parent], sending: info)
    }

    /// One transaction: command, then data in or out, then the device's response.
    @discardableResult
    private func run(_ operation: Operation, _ parameters: [UInt32] = [], sending payload: Data? = nil) throws -> Data {
        let id = transaction
        transaction += 1
        var arguments = Data()
        for parameter in parameters { arguments.append(little: parameter) }
        try send(.command, operation, id, arguments)
        if let payload { try send(.data, operation, id, payload) }

        var received = Data()
        while true {
            let (kind, code, reply, body) = try receive()
            // A late answer to an earlier transaction, or news about the device.
            if kind == .event || (reply != id && operation != .openSession) { continue }
            switch kind {
            case .data: received = body
            case .response:
                guard code == Self.ok else { throw ControllerError.refused(code) }
                return received
            default: throw ControllerError.unexpectedReply
            }
        }
    }

    private func send(_ kind: Kind, _ operation: Operation, _ id: UInt32, _ body: Data) throws {
        var container = Data(capacity: 12 + body.count)
        container.append(little: UInt32(12 + body.count))
        container.append(little: kind.rawValue)
        container.append(little: operation.rawValue)
        container.append(little: id)
        container += body
        for start in stride(from: 0, to: container.count, by: 256 * 1024) {
            try transport.write(container.subdata(in: start..<min(start + 256 * 1024, container.count)))
        }
        // The device cannot tell a full last packet from more to come.
        if container.count.isMultiple(of: transport.maxPacketSize) { try transport.write(Data()) }
    }

    private func receive() throws -> (Kind, UInt16, UInt32, Data) {
        func fill(to count: Int) throws {
            var empty = 0
            while pending.count < count {
                let more = try transport.read(upTo: 512 * 1024)
                empty = more.isEmpty ? empty + 1 : 0
                guard empty < 3 else { throw ControllerError.unexpectedReply }
                pending += more
            }
        }
        try fill(to: 12)
        let header = ByteReader(pending.prefix(12))
        guard let length = header.uint32(0), (12...64 * 1024 * 1024).contains(length),
              let kind = header.uint16(4).flatMap(Kind.init), let code = header.uint16(6), let id = header.uint32(8) else {
            throw ControllerError.unexpectedReply
        }
        try fill(to: Int(length))
        let body = Data(pending.dropFirst(12).prefix(Int(length) - 12))
        pending = Data(pending.dropFirst(Int(length)))
        return (kind, code, id, body)
    }

    private func list(_ data: Data) throws -> [UInt32] {
        let reader = ByteReader(data)
        guard let count = reader.uint32(0), Int(count) * 4 + 4 <= data.count else { throw ControllerError.unexpectedReply }
        return (0..<Int(count)).compactMap { reader.uint32(4 + $0 * 4) }
    }

    /// "20261223T101500", in the device's own time.
    private static func date(_ text: String) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd'T'HHmmss"
        return format.date(from: String(text.prefix(15)))
    }
}

private extension ByteReader {
    /// A length byte, then that many UTF-16 units including the final zero.
    func mtpString(_ at: Int) -> (text: String, end: Int)? {
        guard let count = uint8(at) else { return nil }
        let units = (0..<Int(count)).compactMap { uint16(at + 1 + $0 * 2) }
        guard units.count == Int(count) else { return nil }
        return (String(decoding: units.prefix { $0 != 0 }, as: UTF16.self), at + 1 + Int(count) * 2)
    }
}
