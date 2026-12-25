import Foundation

/// The part of Android's debugging protocol needed to run commands. Only for a controller that accepts them without a key,
/// which DJI's own software never does.
final class ADBSession {
    private enum Kind {
        static let connect: UInt32 = 0x4E58_4E43, askForKey: UInt32 = 0x4854_5541, open: UInt32 = 0x4E45_504F
        static let ready: UInt32 = 0x5941_4B4F, write: UInt32 = 0x4554_5257, close: UInt32 = 0x4553_4C43
    }

    private struct Packet {
        let kind: UInt32
        let from: UInt32
        let to: UInt32
        let body: Data
    }

    private static let headerSize = 24, mostData = 256 * 1024

    private let transport: any BulkTransport
    private var pending = Data()
    private var stream: UInt32 = 0
    /// The most the controller takes in one packet.
    private var limit = 0

    /// Nil when the controller wants a key.
    init?(_ transport: any BulkTransport) throws {
        self.transport = transport
        // DJI's own software never answers, and one that does takes milliseconds.
        transport.patience = 3
        try send(Kind.connect, 0x0100_0001, UInt32(Self.mostData), Data("host::\0".utf8))
        while true {
            let packet = try receive()
            if packet.kind == Kind.askForKey { return nil }
            // Anything else was meant for an app that had this open before.
            guard packet.kind == Kind.connect else { continue }
            limit = Int(packet.to)
            // A command can take half a minute to print anything while DJI Fly starts.
            transport.patience = 60
            return
        }
    }

    /// What a command prints. Throws unless it succeeds.
    @discardableResult
    func shell(_ command: String) throws -> String {
        let request = Data("shell:(\(command)\n) 2>&1; echo \"exit $?\"\0".utf8)
        guard request.count <= limit else { throw ControllerError.unexpectedReply }
        stream += 1
        try send(Kind.open, stream, 0, request)
        var printed = Data()
        while true {
            let packet = try receive()
            guard packet.to == stream else { continue }
            switch packet.kind {
            case Kind.write:
                printed += packet.body
                try send(Kind.ready, stream, packet.from)
            case Kind.close:
                if packet.from != 0 { try send(Kind.close, stream, packet.from) }
                var lines = String(decoding: printed, as: UTF8.self).split(whereSeparator: \.isNewline)
                guard lines.popLast() == "exit 0" else { throw ControllerError.commandFailed }
                return lines.joined(separator: "\n")
            default: break
            }
        }
    }

    private func send(_ kind: UInt32, _ from: UInt32, _ to: UInt32, _ body: Data = Data()) throws {
        var header = Data(capacity: Self.headerSize)
        header.append(little: kind)
        header.append(little: from)
        header.append(little: to)
        header.append(little: UInt32(body.count))
        header.append(little: body.reduce(UInt32(0)) { $0 + UInt32($1) })
        header.append(little: ~kind)
        try transport.write(header)
        guard !body.isEmpty else { return }
        try transport.write(body)
        // The controller cannot tell a full last packet from more to come.
        if body.count.isMultiple(of: transport.maxPacketSize) { try transport.write(Data()) }
    }

    private func receive() throws -> Packet {
        while true {
            try fill(to: Self.headerSize)
            let header = ByteReader(pending.prefix(Self.headerSize))
            guard let kind = header.uint32(0), let from = header.uint32(4), let to = header.uint32(8), let size = header.uint32(12),
                  header.uint32(20) == ~kind, size <= Self.mostData else {
                pending = Data()  // The rest of something sent before this session.
                continue
            }
            let end = Self.headerSize + Int(size)
            try fill(to: end)
            defer { pending = Data(pending.dropFirst(end)) }
            return Packet(kind: kind, from: from, to: to, body: Data(pending.prefix(end).dropFirst(Self.headerSize)))
        }
    }

    /// Asks for no more than is coming, because the controller doesn't mark the end of a full last packet.
    private func fill(to count: Int) throws {
        while pending.count < count {
            let packet = transport.maxPacketSize
            pending += try transport.read(upTo: (count - pending.count + packet - 1) / packet * packet)
        }
    }
}
