import Foundation
import MetalKit
import simd

/// Shared complete SH3 renderer; platform wrappers own only labels and gestures.
@MainActor
final class GaussianMetalRenderer: NSObject, MTKViewDelegate {
    private weak var view: MTKView?
    private var onStatusChange: (String) -> Void = { _ in }
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var pointsBuffer: MTLBuffer?
    private var orderBuffer: MTLBuffer?
    private var spareOrderBuffer: MTLBuffer?
    private var inFlightOrderBuffer: MTLBuffer?
    private var harmonicsBuffer: MTLBuffer?
    private var asset: RenderAsset?
    private var yaw: Float = 0
    private var pitch: Float = 0.1
    private var distance: Float = 1
    private var fieldOfView: Float = .pi / 3
    private var orbitTarget: SIMD3<Float>?
    private var viewpoints: [GaussianViewpoint] = []
    private var selectedViewpoint: Int?
    private var lastCapturedViewpoint = 0
    private var captureZoom: Float = 1
    private var loadedDatasetURL: URL?
    private var viewpointTask: Task<Void, Never>?
    private var viewpointError: String?
    var onViewpointChange: ((Int, Int?) -> Void)?
    private var sorting = false
    private var sortAgain = false
    private var sortError: String?
    private var sortedDirection: SIMD3<Float>?
    private var frameInFlight = false
    private var pendingFrame = false
    private var token = UUID()
    private var isStopped = false
    private var work = GaussianWorkControl()
    private var loadedURL: URL?
    private var lastResetRequest: UUID?
    private var performance = ViewerPerformanceRecorder(source: .metalPresentation)
    private var onPerformanceUpdate: ((ViewerPerformanceSnapshot) -> Void)?
    private struct Camera { var view: simd_float4x4; var projection: simd_float4x4; var viewport: SIMD4<Float>; var eyeAndDegree: SIMD4<Float> }
    private struct RenderAsset {
        var positions: [SIMD4<Float>]
        var center: SIMD3<Float>
        var radius: Float
        var harmonicDegree: Int
        var count: Int { positions.count }
    }
    private struct Prepared {
        var asset: RenderAsset
        var points: MTLBuffer
        var harmonics: MTLBuffer
    }

    func attach(_ view: MTKView, url: URL, onStatusChange: @escaping (String) -> Void) {
        self.view = view
        self.onStatusChange = onStatusChange
        view.delegate = self
        guard let device = view.device, let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "formaGaussianVertex"),
              let fragment = library.makeFunction(name: "formaGaussianFragment") else {
            onStatusChange("Metal or Gaussian shaders are not available on this device.")
            return
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex; descriptor.fragmentFunction = fragment
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = view.colorPixelFormat
        color.isBlendingEnabled = true
        color.sourceRGBBlendFactor = .one; color.destinationRGBBlendFactor = .oneMinusSourceAlpha
        color.sourceAlphaBlendFactor = .one; color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        do { pipeline = try device.makeRenderPipelineState(descriptor: descriptor) }
        catch { onStatusChange("Could not prepare viewfinder Metal: \(error.localizedDescription)"); return }
        queue = device.makeCommandQueue()
        load(url)
    }

    func update(url: URL,resetRequest: UUID?,onPerformanceUpdate: ((ViewerPerformanceSnapshot) -> Void)?,
                captureDatasetURL: URL? = nil) {
        let enablePerformance = self.onPerformanceUpdate == nil && onPerformanceUpdate != nil
        self.onPerformanceUpdate = onPerformanceUpdate
        if loadedURL != url { load(url) }
        configureViewpoints(captureDatasetURL)
        if lastResetRequest != resetRequest {
            lastResetRequest = resetRequest
            if selectedViewpoint != nil { showCapturedView() } else { showOverview() }
        }
        if enablePerformance {
            let currentToken = token
            Task { @MainActor [weak self] in
                guard let self,self.token == currentToken else { return }
                self.onPerformanceUpdate?(self.performance.snapshot())
            }
        }
    }

    private func configureViewpoints(_ directory: URL?) {
        guard directory != loadedDatasetURL else { return }
        viewpointTask?.cancel(); loadedDatasetURL = directory
        viewpoints = []; selectedViewpoint = nil; viewpointError = nil; captureZoom = 1
        onViewpointChange?(0, nil)
        publishAssetStatus()
        guard let directory else { requestSort(); return }
        viewpointTask = Task { [weak self] in
            do {
                let native = try await GaussianViewpoint.load(fromDataset: directory)
                let upright = try native.map { try $0.uprightPresentation }
                try Task.checkCancellation()
                guard let self, !self.isStopped, self.loadedDatasetURL == directory else { return }
                self.viewpoints = upright
                self.selectedViewpoint = upright.isEmpty ? nil : 0
                self.lastCapturedViewpoint = 0; self.captureZoom = 1
                self.onViewpointChange?(upright.count, self.selectedViewpoint)
                self.publishAssetStatus()
                self.requestSort()
            } catch is CancellationError { }
            catch {
                guard let self, self.loadedDatasetURL == directory else { return }
                self.viewpointError = error.localizedDescription
                self.publishAssetStatus()
            }
        }
    }

    func showOverview() {
        selectedViewpoint = nil; orbitTarget = nil
        yaw = 0; pitch = 0.1; fieldOfView = .pi / 3; distance = (asset?.radius ?? 1) * 3.2
        onViewpointChange?(viewpoints.count, viewpoints.isEmpty ? nil : lastCapturedViewpoint)
        publishAssetStatus()
        requestSort()
    }
    func showCapturedView() { selectViewpoint(lastCapturedViewpoint) }
    func previousCapturedView() {
        if let index = GaussianViewpoint.previousIndex(before: selectedViewpoint ?? lastCapturedViewpoint, count: viewpoints.count) {
            selectViewpoint(index)
        }
    }
    func nextCapturedView() {
        if let index = GaussianViewpoint.nextIndex(after: selectedViewpoint ?? lastCapturedViewpoint, count: viewpoints.count) {
            selectViewpoint(index)
        }
    }
    private func selectViewpoint(_ index: Int) {
        guard viewpoints.indices.contains(index) else { return }
        selectedViewpoint = index; lastCapturedViewpoint = index; captureZoom = 1
        onViewpointChange?(viewpoints.count, index)
        publishAssetStatus()
        requestSort()
    }
    private var capturedView: GaussianViewpoint? {
        selectedViewpoint.flatMap { viewpoints.indices.contains($0) ? viewpoints[$0] : nil }
    }

    private func load(_ url: URL) {
        guard let device = view?.device, pipeline != nil else { return }
        work.cancel(); work = GaussianWorkControl(); token = UUID()
        loadedURL = url; sortedDirection = nil; sorting = false; sortAgain = false; sortError = nil
        frameInFlight = false; pendingFrame = false
        pointsBuffer = nil; harmonicsBuffer = nil; asset = nil
        orderBuffer = nil; spareOrderBuffer = nil; inFlightOrderBuffer = nil
        yaw = 0; pitch = 0.1; fieldOfView = .pi / 3; orbitTarget = nil
        onStatusChange("Loading Gaussian 3D…")
        performance = ViewerPerformanceRecorder(source: .metalPresentation)
        let currentToken = token
        let work = self.work
        let performance = self.performance
        GaussianWorkQueue.queue.async { [weak self] in
            let result = Result {
                let started = CACurrentMediaTime()
                let asset = try GaussianAsset.load(url: url, checkCancellation: work.checkCancellation)
                let loaded = CACurrentMediaTime()
                // Metal buffer copies can touch hundreds of MB. Keep those
                // copies off the UI thread as well as decoding and ordering.
                let prepared = try Self.prepare(asset, device: device, work: work)
                performance.loaded(loadSeconds: loaded-started,preparationSeconds: CACurrentMediaTime()-loaded)
                return prepared
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == currentToken, !self.isStopped else { return }
                switch result {
                case .failure(let error): self.onStatusChange(error.localizedDescription)
                case .success(let prepared):
                    self.pointsBuffer = prepared.points; self.harmonicsBuffer = prepared.harmonics
                    self.asset = prepared.asset; self.distance = prepared.asset.radius * 3.2
                    self.onStatusChange(self.status(for: prepared.asset))
                    self.onPerformanceUpdate?(performance.snapshot())
                    self.requestSort()
                }
            }
        }
    }

    nonisolated private static func prepare(_ asset: GaussianAsset, device: MTLDevice,
                                            work: GaussianWorkControl) throws -> Prepared {
        try work.checkCancellation()
        let count = asset.points.count
        let bytes = try GaussianMemoryGuard.bytes(count, stride: MemoryLayout<GaussianPoint>.stride)
        let harmonicBytes = try GaussianMemoryGuard.bytes(max(1,asset.harmonics.count), stride: MemoryLayout<SIMD4<Float>>.stride)
        let positionBytes = try GaussianMemoryGuard.bytes(count, stride: MemoryLayout<SIMD4<Float>>.stride)
        guard bytes <= device.maxBufferLength, harmonicBytes <= device.maxBufferLength,
              asset.points.count <= Int(UInt32.max) else {
            throw RGBDDatasetError.invalid("The model exceeds the space of a metal buffer on this device. Full files are still available to export.")
        }
        // CPU arrays are still live during both GPU copies. Account only for
        // the additional GPU allocations, with a fresh available-memory query.
        try GaussianMemoryGuard.require(try GaussianMemoryGuard.sum(bytes, harmonicBytes, positionBytes), phase: "prepare the full model")
        guard let buffer = asset.points.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: bytes, options: .storageModeShared) }) else {
            throw RGBDDatasetError.invalid("Metal could not reserve memory for the complete model. It releases memory and reopens it. Files are still available to export.")
        }
        try work.checkCancellation()
        let harmonics: MTLBuffer?
        if asset.harmonics.isEmpty {
            var zero = SIMD4<Float>.zero
            harmonics = device.makeBuffer(bytes: &zero, length: harmonicBytes, options: .storageModeShared)
        } else {
            harmonics = asset.harmonics.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: harmonicBytes, options: .storageModeShared) }
        }
        guard let harmonics else {
            throw RGBDDatasetError.invalid("Metal could not reserve memory for all harmonics. It releases memory and reopens the full PLY. Files are still available to export.")
        }
        var positions = [SIMD4<Float>]()
        positions.reserveCapacity(count)
        for (index, point) in asset.points.enumerated() {
            if index.isMultiple(of: 4096) { try work.checkCancellation() }
            positions.append(point.positionOpacity)
        }
        let displayAsset = RenderAsset(positions: positions, center: asset.center, radius: asset.radius, harmonicDegree: asset.harmonicDegree)
        try work.checkCancellation()
        return Prepared(asset: displayAsset, points: buffer, harmonics: harmonics)
    }

    private func publishAssetStatus() {
        if let asset { onStatusChange(status(for: asset)) }
    }

    private func status(for asset: RenderAsset) -> String {
        let camera = selectedViewpoint.map { "Captured view \($0 + 1) of \(viewpoints.count)" } ?? "Free Orbit"
        let issue = (sortError ?? viewpointError).map { "\n\($0)" } ?? ""
        return "\(camera) · \(asset.count.formatted()) splats\(issue)"
    }

    private func viewDirection() -> SIMD3<Float> {
        if let capturedView { return capturedView.backward }
        return simd_normalize(SIMD3<Float>(sin(yaw)*cos(pitch),sin(pitch),cos(yaw)*cos(pitch)))
    }

    private func viewMatrix() -> simd_float4x4 {
        if let capturedView { return capturedView.viewMatrix }
        let target = orbitTarget ?? asset?.center ?? .zero
        let z = viewDirection(), eye = target + z * distance
        let x = simd_normalize(simd_cross(SIMD3<Float>(0,1,0),z)), y = simd_cross(z,x)
        return simd_float4x4(columns: (SIMD4(x.x,y.x,z.x,0), SIMD4(x.y,y.y,z.y,0), SIMD4(x.z,y.z,z.z,0), SIMD4(-simd_dot(x,eye),-simd_dot(y,eye),-simd_dot(z,eye),1)))
    }

    private func requestSort() {
        guard let asset, let device = view?.device, !isStopped else { return }
        requestFrame()
        let direction = viewDirection()
        if sortedDirection == direction, orderBuffer != nil { return }
        if sorting { sortAgain = true; return }
        sorting = true
        let count = asset.count, currentToken = token
        let work = self.work
        let reusable = spareOrderBuffer === inFlightOrderBuffer ? nil : spareOrderBuffer
        if reusable != nil { spareOrderBuffer = nil }
        GaussianWorkQueue.queue.async { [weak self] in
            let result = Result { () throws -> MTLBuffer in
                try work.checkCancellation()
                // Exact keys, two index arrays, histogram and new GPU order.
                let peakBytes = try GaussianDepthOrder.workingBytes(pointCount: count, includeGPUOrder: reusable == nil)
                try GaussianMemoryGuard.require(peakBytes, phase: "sort all Gaussians by depth")
                let indices = try GaussianDepthOrder.sortedIndices(positions: asset.positions, direction: direction,
                                                                  checkCancellation: work.checkCancellation)
                try work.checkCancellation()
                let orderBytes = try GaussianMemoryGuard.bytes(count, stride: MemoryLayout<UInt32>.stride)
                if let reusable {
                    indices.withUnsafeBytes { reusable.contents().copyMemory(from: $0.baseAddress!, byteCount: orderBytes) }
                    return reusable
                }
                try GaussianMemoryGuard.require(orderBytes, phase: "copy the depth order to Metal")
                guard let buffer = indices.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: orderBytes, options: .storageModeShared) }) else {
                    throw RGBDDatasetError.invalid("Metal could not reserve the full depth order. It releases memory and reopens the viewer. Files are still available to export.")
                }
                return buffer
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == currentToken, !self.isStopped else { return }
                self.sorting = false
                switch result {
                case .success(let buffer):
                    self.spareOrderBuffer = self.orderBuffer
                    self.orderBuffer = buffer; self.sortedDirection = direction
                    if self.sortError != nil { self.sortError = nil; self.publishAssetStatus() }
                case .failure(let error):
                    let message = error.localizedDescription
                    if self.sortError != message { self.sortError = message; self.publishAssetStatus() }
                }
                self.requestFrame()
                if self.sortAgain { self.sortAgain = false; self.requestSort() }
            }
        }
    }

    private func requestFrame() {
        guard !isStopped else { return }
        if frameInFlight { pendingFrame = true }
        else {
            #if os(macOS)
            view?.needsDisplay = true
            #else
            view?.setNeedsDisplay()
            #endif
        }
    }

    func orbit(deltaX: Float, deltaY: Float) {
        guard deltaX.isFinite, deltaY.isFinite else { return }
        if let camera = capturedView {
            let back = camera.backward
            distance = max(0.01, simd_dot((asset?.center ?? .zero) - camera.position, -back))
            orbitTarget = camera.position - back * distance
            yaw = atan2(back.x, back.z); pitch = asin(min(1, max(-1, back.y)))
            fieldOfView = 2 * atan(Float(camera.imageHeight) / (2 * camera.intrinsics[1][1] * captureZoom))
            selectedViewpoint = nil; onViewpointChange?(viewpoints.count, lastCapturedViewpoint)
            publishAssetStatus()
        }
        yaw -= deltaX * 0.008
        pitch = min(1.53,max(-1.53,pitch + deltaY * 0.008))
        requestSort()
    }

    func zoom(scale: Float) {
        if capturedView != nil {
            let next = captureZoom * scale
            guard next.isFinite, next > 0 else { return }
            captureZoom = next; requestFrame(); return
        }
        guard scale.isFinite, scale > 0 else { return }
        let next = fieldOfView / scale
        guard next.isFinite, next > 0 else { return }
        // Optical zoom keeps the camera outside the content bounding sphere.
        // It cannot cross through the model or invalidate its depth ordering.
        fieldOfView = min(.pi * 0.95,max(0.000001,next))
        if orderBuffer == nil { requestSort() } else { requestFrame() }
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { requestFrame() }
    func draw(in view: MTKView) {
        if frameInFlight { pendingFrame = true; return }
        guard let pointsBuffer, let orderBuffer, let harmonicsBuffer, let pipeline, let queue, let asset,
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let command = queue.makeCommandBuffer() else { return }
        let w = Float(view.drawableSize.width), h = Float(view.drawableSize.height)
        guard w > 0, h > 0 else { return }
        let f: Float = 1/tan(fieldOfView/2), near: Float = max(0.0000001,asset.radius*0.00001), far = max(asset.radius*100,distance*20)
        var projection = simd_float4x4(columns: (SIMD4(f*h/w,0,0,0),SIMD4(0,f,0,0),SIMD4(0,0,far/(near-far),-1),SIMD4(0,0,far*near/(near-far),0)))
        var viewport = SIMD4(w,h,f*h*0.5,f*h*0.5)
        var captureViewport: MTLViewport?
        var captureScissor: MTLScissorRect?
        if let capturedView {
            do {
                let calibrated = try capturedView.projection(viewport: SIMD2(w,h), near: near, far: far, zoom: captureZoom)
                projection = calibrated.matrix
                let origin = calibrated.viewportOrigin, size = calibrated.viewportSize
                viewport = SIMD4(size.x,size.y,calibrated.focalPixels.x,calibrated.focalPixels.y)
                captureViewport = MTLViewport(originX: Double(origin.x), originY: Double(origin.y),
                                              width: Double(size.x), height: Double(size.y), znear: 0, zfar: 1)
                let x = max(0,Int(floor(origin.x))), y = max(0,Int(floor(origin.y)))
                captureScissor = MTLScissorRect(x: x, y: y, width: min(Int(w)-x, Int(ceil(origin.x+size.x))-x),
                                               height: min(Int(h)-y, Int(ceil(origin.y+size.y))-y))
            } catch {
                onStatusChange(error.localizedDescription); return
            }
        }
        let viewTransform = viewMatrix()
        let eye = viewTransform.inverse.columns.3
        var camera = Camera(view: viewTransform, projection: projection, viewport: viewport, eyeAndDegree: SIMD4(eye.x,eye.y,eye.z,Float(asset.harmonicDegree)))
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let captureViewport { encoder.setViewport(captureViewport) }
        if let captureScissor { encoder.setScissorRect(captureScissor) }
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(pointsBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(orderBuffer, offset: 0, index: 1)
        encoder.setVertexBuffer(harmonicsBuffer, offset: 0, index: 3)
        encoder.setVertexBytes(&camera, length: MemoryLayout<Camera>.stride, index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: asset.count)
        let currentToken = token
        #if !targetEnvironment(simulator)
        let performance = self.performance
        drawable.addPresentedHandler { [weak self] presented in
            guard let snapshot = performance.frame(at: presented.presentedTime) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self,self.token == currentToken,!self.isStopped else { return }
                self.onPerformanceUpdate?(snapshot)
            }
        }
        #endif
        frameInFlight = true
        inFlightOrderBuffer = orderBuffer
        command.addCompletedHandler { [weak self] completed in
            let message = completed.error?.localizedDescription
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == currentToken, !self.isStopped else { return }
                self.frameInFlight = false
                self.inFlightOrderBuffer = nil
                if let message {
                    self.onStatusChange("Metal could not draw model: \(message) . Full files are still available to export.")
                }
                if self.pendingFrame { self.pendingFrame = false; self.requestFrame() }
            }
        }
        encoder.endEncoding(); command.present(drawable); command.commit()
    }
    func stop() {
        viewpointTask?.cancel(); viewpointTask = nil; viewpoints = []; onViewpointChange = nil
        work.cancel(); isStopped = true; token = UUID(); view?.delegate = nil; view = nil
        frameInFlight = false; pendingFrame = false
        asset = nil; pointsBuffer = nil; orderBuffer = nil; harmonicsBuffer = nil; pipeline = nil; queue = nil
        spareOrderBuffer = nil; inFlightOrderBuffer = nil
    }
}
