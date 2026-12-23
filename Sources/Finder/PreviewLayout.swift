import Foundation

struct PreviewLayout {
    let size: CGSize
    let video: CGRect

    init?(content: CGSize, screen: CGSize) {
        let bar = 32.0
        guard content.width.isFinite, content.height.isFinite,
              content.width > 0, content.height > 0,
              screen.width >= 400, screen.height >= 240 else { return nil }
        let scale = min(1, screen.width * 0.84 / content.width, (screen.height * 0.84 - bar) / content.height)
        let w = (content.width * scale).rounded(), h = (content.height * scale).rounded()
        guard w > 0, h > 0 else { return nil }
        size = CGSize(width: max(380, w), height: h + bar)
        video = CGRect(x: (size.width - w) / 2, y: 0, width: w, height: h)
    }
}
