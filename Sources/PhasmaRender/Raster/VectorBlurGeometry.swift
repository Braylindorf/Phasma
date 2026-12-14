import PhasmaCore

/// The shared logical raster for packed and isolated vector blur.
enum VectorBlurGeometry {
    static func layout(in nodes: [DrawNode], grid: RasterGrid) throws -> PackedBlur.Layout? {
        guard nodes.count > 1, nodes.contains(where: { if case .blurred = $0 { true } else { false } }) else { return nil }
        var items: [PackedBlur.Item] = []
        var fills: [PathRasterizer.AtlasFill] = []
        items.reserveCapacity(nodes.count)
        fills.reserveCapacity(nodes.count)
        for (index, node) in nodes.enumerated() {
            let children: [DrawNode], bounds: Rect, ink: Rect, sigma: Vec2
            switch node {
            case .blurred(let radius, let cluster):
                children = cluster
                sigma = Self.sigma(radius)
                ink = Self.bounds(cluster, scale: grid.scale)
                guard !ink.isEmpty else { continue }
                bounds = padded(ink, sigma: sigma, scale: grid.scale)
            case .fill(let fill):
                guard fill.blendMode == .normal, case .solid = fill.paint, fill.opacity > 0 else { continue }
                children = [node]
                sigma = .zero
                ink = fill.path.controlBounds
                bounds = ink.intersection(grid.rect)
            default:
                continue
            }
            guard !bounds.isEmpty, !bounds.intersection(grid.rect).isEmpty else { continue }
            let local = try RasterGrid(covering: bounds, scale: grid.scale)
            guard local.size.width + 2 <= PackedBlur.side, local.size.height + 2 <= PackedBlur.side else { continue }
            let fillRange = try PathRasterizer.appendAtlasFills(children, in: local,
                                                               singleBounds: children.count == 1 ? ink : nil, to: &fills)
            items.append(PackedBlur.Item(index: index, grid: local,
                                         sigma: SIMD2(Float(sigma.x * grid.scale), Float(sigma.y * grid.scale)),
                                         children: children, ink: fillRange))
        }
        guard items.count > 1 else { return nil }
        return PackedBlur.layout(items, fills: fills)
    }

    static func sigma(_ radius: Vec2) -> Vec2 {
        Vec2(radius.x.isFinite ? max(0, radius.x) : 0, radius.y.isFinite ? max(0, radius.y) : 0)
    }

    static func padded(_ bounds: Rect, sigma: Vec2, scale: Double) -> Rect {
        let x = blurPadding(sigma.x, scale: scale), y = blurPadding(sigma.y, scale: scale)
        return Rect(x: bounds.x - x, y: bounds.y - y, width: bounds.width + 2 * x, height: bounds.height + 2 * y)
    }

    private static func blurPadding(_ sigma: Double, scale: Double) -> Double {
        let vectorPadding = GaussianSupport.expansion(sigma: sigma)
        guard scale > 1 else { return vectorPadding }
        // Filter topology is chosen from the sigma the GPU actually receives, in texels.
        let texelPadding = BlurKernel.expansion(radius: Double(Float(sigma * scale)))
        return max(vectorPadding, texelPadding / scale)
    }

    /// Only blur whose actual footprint exceeds the model's nominal padding can extend a layer.
    /// Explicit line clips still bound their children.
    static func overhang(_ nodes: [DrawNode], scale: Double) -> Rect {
        nodes.reduce(.zero) { extra, node in
            switch node {
            case .blurred(let radius, let children):
                let sigma = Self.sigma(radius)
                if blurPadding(sigma.x, scale: scale) > GaussianSupport.expansion(sigma: sigma.x) ||
                    blurPadding(sigma.y, scale: scale) > GaussianSupport.expansion(sigma: sigma.y) ||
                    !overhang(children, scale: scale).isEmpty {
                    let ink = Self.bounds(children, scale: scale)
                    if !ink.isEmpty { return extra.union(padded(ink, sigma: sigma, scale: scale)) }
                }
                return extra
            case .group(_, _, let children):
                return extra.union(overhang(children, scale: scale))
            case .clipped(let clip, let children):
                return extra.union(overhang(children, scale: scale).intersection(clip))
            case .fill, .image:
                return extra
            }
        }
    }

    static func bounds(_ nodes: [DrawNode], scale: Double) -> Rect {
        nodes.reduce(.zero) { bounds, node in
            let ink: Rect
            switch node {
            case .fill(let fill): ink = fill.path.controlBounds
            case .image(let image): ink = image.transform.boundingBox(of: image.rect)
            case .group(_, _, let children): ink = Self.bounds(children, scale: scale)
            case .blurred(let radius, let children):
                let child = Self.bounds(children, scale: scale)
                ink = child.isEmpty ? .zero : padded(child, sigma: Self.sigma(radius), scale: scale)
            case .clipped(let rect, let children): ink = Self.bounds(children, scale: scale).intersection(rect)
            }
            return bounds.union(ink)
        }
    }
}
