import AppKit

// Paired mode uses the child's existing pipes exclusively for geometry.
// Each process applies only its own warp. No synchronous request or reply.
final class WindowPair {
    private let output: FileHandle
    private let pose: (Bool) -> WindowPose
    private var sent: WindowPose?
    private var other: WindowPose?
    private var connected = true

    init(input: FileHandle, output: FileHandle, pose: @escaping (Bool) -> WindowPose,
         closed: @escaping () -> Void) {
        self.output = output
        self.pose = pose
        let fd = output.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        connected = flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
        listen(input, receive: { [weak self] (state: WindowPose) in
            self?.other = state
        }, closed: { [weak self] in
            self?.connected = false
            self?.other = nil
            closed()
        })
    }

    func sample(dragging: Bool, enabled: Bool) -> (origin: Point, contact: Contact?)? {
        guard connected else { return nil }
        var state = pose(dragging)
        state.visible = state.visible && enabled
        if sent != state, var packet = try? JSONEncoder().encode(state) {
            packet.append(10)
            // Below PIPE_BUF a nonblocking pipe write is atomic. If full,
            // retry only the latest pose at the next simulation tick.
            if packet.count <= PIPE_BUF {
                let written = packet.withUnsafeBytes { bytes in
                    Darwin.write(output.fileDescriptor, bytes.baseAddress, bytes.count)
                }
                if written == packet.count { sent = state }
            }
        }
        return (state.origin, other.flatMap { Contact(state, $0) })
    }
}
