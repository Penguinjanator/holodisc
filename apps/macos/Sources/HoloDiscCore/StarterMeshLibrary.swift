import Foundation
import simd

/// Bundled high-resolution sculpted 3D hero reliefs, analytical sacred geometry,
/// and recessed parallax backdrop meshes shipped as compact `HDM1` binaries
/// (Apache-2.0, 1:1 parity with Desktop `starterMeshData.ts`).
public enum SculptedStarterMesh: String, Sendable, Codable, CaseIterable, Identifiable {
    case moonlitCat = "moonlit_cat"
    case cyberValkyrie = "cyber_valkyrie"
    case celestialDragon = "celestial_dragon"
    case twinKoi = "twin_koi"
    case phoenixCrest = "phoenix_crest"
    case sacredMerkabaCrown = "sacred_merkaba_crown"
    case sacredFlowerLattice = "sacred_flower_lattice"
    case sacredHorizonRings = "sacred_horizon_rings"
    case sacredMetatronFG = "sacred_metatron_fg"
    case sacredMetatronBG = "sacred_metatron_bg"
    case sacredLotusFG = "sacred_lotus_fg"
    case sacredTorusVortex = "sacred_torus_vortex"
    case backdropLunarOrbital = "backdrop_lunar_orbital"
    case backdropCyberHalo = "backdrop_cyber_halo"
    case backdropEclipseCompass = "backdrop_eclipse_compass"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .moonlitCat: "Moonlit Cat"
        case .cyberValkyrie: "Cyber Valkyrie"
        case .celestialDragon: "Celestial Dragon"
        case .twinKoi: "Twin Koi"
        case .phoenixCrest: "Phoenix Crest"
        case .sacredMerkabaCrown: "Merkaba Crown"
        case .sacredFlowerLattice: "Flower of Life Lattice"
        case .sacredHorizonRings: "Stereo Horizon Rings"
        case .sacredMetatronFG: "Metatron's Cube"
        case .sacredMetatronBG: "Seed of Life Dodecagram"
        case .sacredLotusFG: "Sacred Lotus Crown"
        case .sacredTorusVortex: "Harmonic Torus Vortex"
        case .backdropLunarOrbital: "Lunar Orbital Halo"
        case .backdropCyberHalo: "Cyber Telemetry Halo"
        case .backdropEclipseCompass: "Celestial Eclipse Compass"
        }
    }

    public var mesh: TriangleMesh {
        StarterMeshLibrary.mesh(for: self)
    }
}

public enum StarterMeshLibrary {
    private final class CacheBox: @unchecked Sendable {
        let lock = NSLock()
        var meshes: [SculptedStarterMesh: TriangleMesh] = [:]
    }

    private static let cache = CacheBox()

    public static func meshURL(for kind: SculptedStarterMesh) -> URL? {
        let fileName = "\(kind.rawValue).hdm1"
        if let appRes = Bundle.main.resourceURL?.appending(path: "StarterMeshes/\(fileName)"),
           FileManager.default.fileExists(atPath: appRes.path) {
            return appRes
        }
        if let modURL = Bundle.module.url(forResource: kind.rawValue, withExtension: "hdm1", subdirectory: "StarterMeshes") {
            return modURL
        }
        if let directURL = Bundle.main.url(forResource: kind.rawValue, withExtension: "hdm1", subdirectory: "StarterMeshes") {
            return directURL
        }
        let sourceFallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Resources/StarterMeshes/\(fileName)")
        if FileManager.default.fileExists(atPath: sourceFallback.path) {
            return sourceFallback
        }
        return nil
    }

    public static func mesh(for kind: SculptedStarterMesh) -> TriangleMesh {
        cache.lock.lock()
        if let cached = cache.meshes[kind] {
            cache.lock.unlock()
            return cached
        }
        cache.lock.unlock()

        let loaded: TriangleMesh
        if let url = meshURL(for: kind),
           let data = try? Data(contentsOf: url),
           let decoded = try? ProjectStore.decodeMesh(data, file: url.lastPathComponent),
           !decoded.isEmpty {
            loaded = decoded
        } else {
            loaded = ParametricShape.icosahedron.mesh
        }

        cache.lock.lock()
        cache.meshes[kind] = loaded
        cache.lock.unlock()
        return loaded
    }
}
