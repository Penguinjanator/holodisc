import HoloDiscCore
import SwiftUI

struct FullParallaxPreview: View {
    let project: DiscProject
    @Environment(\.dismiss) private var dismiss
    @State private var pose = SIMD2<Int>(0, 0)
    @State private var image: CGImage?

    var body: some View {
        VStack(spacing: 12) {
            Text("Full parallax preview").font(.headline)
            ZStack {
                Color.black
                if let image {
                    Image(decorative: image, scale: 1).resizable()
                } else { ProgressView() }
            }
            .frame(width: 400, height: 400)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                let x = Int((event.location.x / 25).rounded()) - 8
                let y = 8 - Int((event.location.y / 25).rounded())
                pose = SIMD2(min(8, max(-8, x)), min(8, max(-8, y)))
            })
            .task(id: pose) {
                let snapshot = project, eye = pose
                let render = Task.detached(priority: .userInitiated) {
                    var models = snapshot
                    models.layers.removeAll { $0.kind != .model3D || !$0.isVisible }
                    return FullParallax.render(MultiviewProjector.placedMeshes(models),
                                               horizontal: eye.x, vertical: eye.y)
                }
                let pixels = await withTaskCancellationHandler(operation: { await render.value },
                                                               onCancel: { render.cancel() })
                let size = FullParallax.size
                guard !Task.isCancelled, pixels.count == size * size,
                      let provider = CGDataProvider(data: Data(pixels) as CFData) else { return }
                image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8,
                                bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                                decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
            Text("\(pose.x)° × \(pose.y)° · 53 cm · Model layers only").monospacedDigit()
            Text("Drag to look around the 3D model. This simulation shows horizontal and vertical movement. Standard burns encode one axis.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .frame(width: 400)
        .padding(20)
    }
}
