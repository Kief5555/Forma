import Foundation

enum LiDARProcessingPipeline {
    static func process(mesh: MeshSnapshot, datasetDirectory: URL, duration: TimeInterval, mode: ScanMode,
                        quality: LiDARQualitySettings? = nil,
                        control: ProcessingControl? = nil,
                        progress: @escaping @Sendable (String, Double) -> Void) async throws -> CaptureResult {
        let gate = control ?? ProcessingControl.current
        let worker = Task.detached(priority: .userInitiated) {
            try ProcessingControl.withControl(gate) {
            try ProcessingControl.checkpoint()
            try MeshExporter.validate(mesh)
            let manifest = try RGBDDatasetManifest.load(from: datasetDirectory)
            let settings = quality ?? manifest.lidarQuality ?? LiDARQualitySettings()
            try settings.validate()
            let workspace = datasetDirectory.deletingLastPathComponent()
            let originalMeshURL = datasetDirectory.appendingPathComponent("malla-original.json")
            if FileManager.default.fileExists(atPath: originalMeshURL.path) {
                let stored = try JSONDecoder().decode(MeshSnapshot.self, from: Data(contentsOf: originalMeshURL))
                guard stored.vertices == mesh.vertices, stored.triangles == mesh.triangles else {
                    throw RGBDDatasetError.invalid("These source files belong to a different mesh. Reprocess the original mesh to preserve its provenance.")
                }
            } else {
                try JSONEncoder().encode(mesh).write(to: originalMeshURL, options: .atomic)
            }
            progress("Joining compatible edges", 0)
            var preparedMesh = mesh
            var continuityMetrics: [String: Double] = [:]
            var continuityNote = ""
            do {
                let continuity = try MeshContinuity.process(mesh) { progress("Joining compatible edges", $0 * 0.08) }
                preparedMesh = continuity.mesh
                continuityMetrics = continuity.metrics.statistics
            } catch is CancellationError { throw CancellationError() }
            catch {
                // Preserve raw ARKit geometry when conservative joining is inapplicable.
                continuityMetrics["continuityKeptOriginal"] = 1
                continuityNote = " The original mesh was preserved without joining edges: \(error.localizedDescription)"
            }
            try ProcessingControl.checkpoint()
            progress("Checking flat surfaces without altering edges", 0.1)
            let planar = try MeshPlanarDenoiser.process(preparedMesh, configuration: settings.planarConfiguration)
            preparedMesh = planar.mesh
            let modelDirectory = workspace.appendingPathComponent("ModeloTexturizado", isDirectory: true)
            if FileManager.default.fileExists(atPath: modelDirectory.path) { try FileManager.default.removeItem(at: modelDirectory) }
            try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
            progress("Preparing calibrated photographs and poses", 0.12)
            if !manifest.frames.isEmpty {
                try COLMAPDatasetExporter.prepare(datasetDirectory: datasetDirectory, mesh: mesh, manifest: manifest)
            }
            let baked = try LiDARTextureBaker.bake(mesh: preparedMesh, keyframes: manifest.frames,
                datasetDirectory: datasetDirectory, outputDirectory: modelDirectory) { fraction in
                    progress("Baking photo textures", 0.12 + 0.88 * fraction)
                }
            let observed = baked.texturedFaceCount
            let total = observed + baked.unobservedFaceCount
            let note = (manifest.frames.isEmpty
                ? "LiDAR mesh with neutral material. This capture has no photos."
                : "Photos cover \(observed.formatted()) of \(total.formatted()) faces. Uncovered faces use a neutral material. Forma applied verified exposure corrections to \(baked.adjustedPhotoCount) photos and created \(baked.atlasMaterialCount) textures at native pixel density. The original mesh, photos, and calibration are saved.") + continuityNote + (settings.correctPlanarNoise ? " Planar noise correction used a tolerance of \(settings.planarToleranceMeters * 1000) mm. See the report for the accepted regions." : "")
            var result = CaptureResult(mesh: preparedMesh, modelURL: baked.objURL, auxiliaryURLs: [originalMeshURL], mode: mode, duration: duration,
                note: note, cleanupDirectory: workspace)
            result.modelPackageURL = modelDirectory
            result.captureDatasetURL = datasetDirectory
            result.statistics = ["texturedFaces": Double(observed), "unobservedFaces": Double(baked.unobservedFaceCount),
                "keyframes": Double(manifest.frames.count), "maxImageWidth": Double(manifest.frames.map(\.imageWidth).max() ?? 0),
                "maxImageHeight": Double(manifest.frames.map(\.imageHeight).max() ?? 0),
                "textureCoverage": total > 0 ? Double(observed)/Double(total) : 0,
                "textureSelectionSeconds": baked.selectionSeconds,
                "textureCoherenceSeconds": baked.coherenceSeconds,
                "textureProcessingSeconds": baked.totalSeconds,
                "textureSourceBoundaryEdgesBefore": Double(baked.sourceBoundaryEdgesBefore),
                "textureSourceBoundaryEdgesAfter": Double(baked.sourceBoundaryEdgesAfter),
                "textureCoherenceReassignedFaces": Double(baked.coherenceReassignedFaces),
                "photometricSeconds": baked.photometricSeconds,
                "seamSampleCount": Double(baked.seamSampleCount),
                "seamValidationSampleCount": Double(baked.seamValidationSampleCount),
                "seamLinkCount": Double(baked.seamLinkCount),
                "adjustedPhotoCount": Double(baked.adjustedPhotoCount),
                "photometricImageDecodeCount": Double(baked.photometricImageDecodeCount),
                "seamRMSEBefore": baked.seamRMSEBefore,
                "seamRMSEAfter": baked.seamRMSEAfter,
                "seamLogRMSEBefore": baked.seamLogRMSEBefore,
                "seamLogRMSEAfter": baked.seamLogRMSEAfter,
                "sourceTextureCount": Double(baked.sourceTextureCount),
                "atlasPageCount": Double(baked.atlasPageCount),
                "atlasMaterialCount": Double(baked.atlasMaterialCount),
                "atlasDedicatedOriginalCount": Double(baked.atlasDedicatedOriginalCount),
                "atlasSourcePixels": Double(baked.atlasSourcePixels),
                "atlasCroppedPixels": Double(baked.atlasCroppedPixels),
                "atlasEncodedPixels": Double(baked.atlasEncodedPixels),
                "atlasDedicatedOriginalPixels": Double(baked.atlasDedicatedOriginalPixels),
                "atlasBytesWritten": Double(baked.atlasBytesWritten),
                "atlasSeconds": baked.atlasSeconds]
            result.statistics?.merge(continuityMetrics, uniquingKeysWith: { _, new in new })
            result.statistics?.merge(planar.metrics.statistics, uniquingKeysWith: { _, new in new })
            result.statistics?["nativePlaneAssistanceRequested"] = settings.nativePlaneAssistance ? 1 : 0
            result.statistics?["densePhotographsRequested"] = settings.densePhotographs ? 1 : 0
            result.statistics?["planarCorrectionRequested"] = settings.correctPlanarNoise ? 1 : 0
            try JSONEncoder().encode(settings).write(to: modelDirectory.appendingPathComponent("calidad-geometrica.json"), options: .atomic)
            let textureReport: [String: Any] = [
                "schema": 1, "exposureMethod": "anchored scalar gain in linear sRGB; held-out RGB and relative log-luminance validation",
                "photoExposureGains": baked.photoExposureGains,
                "exposureReferencePhotos": baked.exposureReferencePhotos,
                "sourceRastersResized": false, "surfacesAdded": 0,
                "statistics": result.statistics ?? [:]
            ]
            try JSONSerialization.data(withJSONObject: textureReport, options: [.prettyPrinted, .sortedKeys])
                .write(to: modelDirectory.appendingPathComponent("texturizado.json"), options: .atomic)
            for (name, value) in manifest.captureMetrics ?? [:] where value.isFinite {
                result.statistics?["capture_" + name] = value
            }
            progress("Textures and Source Files Ready", 1)
            return result
            }
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: {
            gate?.cancel()
            worker.cancel()
        })
    }
}
