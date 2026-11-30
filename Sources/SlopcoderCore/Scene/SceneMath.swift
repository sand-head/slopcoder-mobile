// The viewport's arithmetic: vectors, matrices, the orbit camera and the ground
// grid. Ported from `viewport-core.mjs` in the slopcoder repo, which is in turn
// held to the modelling engine's own renderer, so a grid square and a named
// view mean the same thing in an agent's render, in the browser and here.
//
// Conventions are the engine's: Z is up, +X is right, the front view looks
// along +Y, units are metres. A matrix is sixteen numbers, column-major, for
// column vectors — the order the scene manifest stores each object's matrix in
// and the order a GPU takes them.

import Foundation

public typealias Vec3 = SIMD3<Double>

public enum SceneMath {
    public static func dot(_ a: Vec3, _ b: Vec3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }

    public static func cross(_ a: Vec3, _ b: Vec3) -> Vec3 {
        Vec3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }

    public static func length(_ a: Vec3) -> Double { (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot() }

    /// A unit vector; something with no direction points up rather than nowhere.
    public static func normalize(_ a: Vec3) -> Vec3 {
        let l = length(a)
        return l > 1e-20 ? a / l : Vec3(0, 0, 1)
    }
}

/// A 4×4 matrix, column-major.
public struct Mat4: Equatable, Sendable {
    public var m: [Double]

    public init(_ m: [Double]) {
        precondition(m.count == 16)
        self.m = m
    }

    public static let identity = Mat4([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1])

    /// As a GPU wants it.
    public var floats: [Float] { m.map { Float($0) } }

    /// a · b: apply b first, then a.
    public static func * (a: Mat4, b: Mat4) -> Mat4 {
        var out = [Double](repeating: 0, count: 16)
        for column in 0..<4 {
            for row in 0..<4 {
                var sum = 0.0
                for k in 0..<4 { sum += a.m[k * 4 + row] * b.m[column * 4 + k] }
                out[column * 4 + row] = sum
            }
        }
        return Mat4(out)
    }

    /// A point through the matrix, perspective divide included.
    public func transformPoint(_ p: Vec3) -> Vec3 {
        let w = m[3] * p.x + m[7] * p.y + m[11] * p.z + m[15]
        return Vec3(
            (m[0] * p.x + m[4] * p.y + m[8] * p.z + m[12]) / w,
            (m[1] * p.x + m[5] * p.y + m[9] * p.z + m[13]) / w,
            (m[2] * p.x + m[6] * p.y + m[10] * p.z + m[14]) / w
        )
    }

    /// A direction through the matrix: no translation, no divide.
    public func transformDirection(_ d: Vec3) -> Vec3 {
        Vec3(
            m[0] * d.x + m[4] * d.y + m[8] * d.z,
            m[1] * d.x + m[5] * d.y + m[9] * d.z,
            m[2] * d.x + m[6] * d.y + m[10] * d.z
        )
    }

    /// The inverse of an affine matrix (last row 0 0 0 1), which is what an
    /// object's world matrix is. Nil when it flattens space and has none.
    public var affineInverse: Mat4? {
        let a = m[0], b = m[1], c = m[2], d = m[4], e = m[5], f = m[6], g = m[8], h = m[9], i = m[10]
        let co0 = e * i - f * h, co1 = f * g - d * i, co2 = d * h - e * g
        let determinant = a * co0 + b * co1 + c * co2
        guard abs(determinant) > 1e-20, determinant.isFinite else { return nil }
        let inv = 1 / determinant
        // The inverse of the upper 3×3, column-major.
        let r: [Double] = [
            co0 * inv, (c * h - b * i) * inv, (b * f - c * e) * inv,
            co1 * inv, (a * i - c * g) * inv, (c * d - a * f) * inv,
            co2 * inv, (b * g - a * h) * inv, (a * e - b * d) * inv,
        ]
        let tx = m[12], ty = m[13], tz = m[14]
        return Mat4([
            r[0], r[1], r[2], 0,
            r[3], r[4], r[5], 0,
            r[6], r[7], r[8], 0,
            -(r[0] * tx + r[3] * ty + r[6] * tz),
            -(r[1] * tx + r[4] * ty + r[7] * tz),
            -(r[2] * tx + r[5] * ty + r[8] * tz), 1,
        ])
    }

    /// The upper 3×3, inverse-transposed, as nine numbers: what normals go
    /// through so a non-uniform scale does not tilt them. Also the determinant,
    /// whose sign says whether the matrix mirrors (and so flips which way
    /// triangles wind on screen).
    public var normalMatrix: (matrix: [Double], determinant: Double) {
        let a = m[0], b = m[1], c = m[2], d = m[4], e = m[5], f = m[6], g = m[8], h = m[9], i = m[10]
        let co0 = e * i - f * h, co1 = f * g - d * i, co2 = d * h - e * g
        let determinant = a * co0 + b * co1 + c * co2
        let inv = abs(determinant) > 1e-20 ? 1 / determinant : 0
        // The cofactor matrix divided by the determinant is the inverse transpose.
        return ([
            co0 * inv, co1 * inv, co2 * inv,
            (c * h - b * i) * inv, (a * i - c * g) * inv, (b * g - a * h) * inv,
            (b * f - c * e) * inv, (c * d - a * f) * inv, (a * e - b * d) * inv,
        ], determinant)
    }
}

/// Which depth range a projection writes. WebGL's clip space runs z from -1 to
/// 1, which is what the reference tests are written against; Metal's runs 0 to 1.
public enum ClipDepth: Sendable {
    case minusOneToOne
    case zeroToOne
}

public enum SceneProjection {
    /// Vertical field of view, matching the engine's perspective renders.
    public static let fovY = 35 * Double.pi / 180

    public static func perspective(fovY: Double, aspect: Double, near: Double, far: Double, depth: ClipDepth = .minusOneToOne) -> Mat4 {
        let f = 1 / tan(fovY / 2)
        var out = [Double](repeating: 0, count: 16)
        out[0] = f / aspect
        out[5] = f
        out[11] = -1
        switch depth {
        case .minusOneToOne:
            out[10] = (far + near) / (near - far)
            out[14] = (2 * far * near) / (near - far)
        case .zeroToOne:
            out[10] = far / (near - far)
            out[14] = (far * near) / (near - far)
        }
        return Mat4(out)
    }

    /// Parallel projection: a box 2·halfWidth by 2·halfHeight.
    public static func orthographic(halfWidth: Double, halfHeight: Double, near: Double, far: Double, depth: ClipDepth = .minusOneToOne) -> Mat4 {
        var out = [Double](repeating: 0, count: 16)
        out[0] = 1 / halfWidth
        out[5] = 1 / halfHeight
        out[15] = 1
        switch depth {
        case .minusOneToOne:
            out[10] = -2 / (far - near)
            out[14] = -(far + near) / (far - near)
        case .zeroToOne:
            out[10] = -1 / (far - near)
            out[14] = -near / (far - near)
        }
        return Mat4(out)
    }
}

/// The camera's axes and position for an orbit around a target.
public struct OrbitBasis: Equatable, Sendable {
    public var right: Vec3
    public var up: Vec3
    /// From the target toward the eye.
    public var back: Vec3
    public var eye: Vec3

    /// Built from the angles rather than from a fixed up vector, so looking
    /// straight down is as well defined as any other direction (top view: X
    /// right, Y up).
    public init(target: Vec3, distance: Double, azimuth: Double, elevation: Double) {
        let az = azimuth * Double.pi / 180
        let el = elevation * Double.pi / 180
        back = Vec3(cos(el) * cos(az), cos(el) * sin(az), sin(el))
        right = Vec3(-sin(az), cos(az), 0)
        up = SceneMath.cross(back, right)
        eye = target + back * distance
    }

    public var viewMatrix: Mat4 {
        Mat4([
            right.x, up.x, back.x, 0,
            right.y, up.y, back.y, 0,
            right.z, up.z, back.z, 0,
            -SceneMath.dot(right, eye), -SceneMath.dot(up, eye), -SceneMath.dot(back, eye), 1,
        ])
    }
}

/// A named viewpoint, as orbit angles in degrees. They are the engine's and
/// Blender's: "front" is seen from -Y with X to the right and Z up.
public enum SceneView: String, CaseIterable, Sendable {
    case front, back, right, left, top, bottom, iso

    public var azimuth: Double {
        switch self {
        case .front, .top, .bottom: return -90
        case .back: return 90
        case .right: return 0
        case .left: return 180
        // The engine's three-quarter view: from the direction (1, -1.25, 0.8).
        case .iso: return atan2(-1.25, 1) * 180 / Double.pi
        }
    }

    public var elevation: Double {
        switch self {
        case .front, .back, .right, .left: return 0
        case .top: return 90
        case .bottom: return -90
        case .iso: return asin(0.8 / (1 + 1.25 * 1.25 + 0.8 * 0.8).squareRoot()) * 180 / Double.pi
        }
    }

    /// Named views are parallel projections; the three-quarter view is perspective.
    public var orthographic: Bool { self != .iso }
}

/// A box in world space.
public struct SceneBounds: Equatable, Sendable {
    public var min: Vec3
    public var max: Vec3
    /// Nothing is in the scene; the box is only something to frame.
    public var empty: Bool

    public init(min: Vec3, max: Vec3, empty: Bool = false) {
        self.min = min
        self.max = max
        self.empty = empty
    }

    /// What an empty scene frames: a unit box standing on the ground.
    public static let unit = SceneBounds(min: Vec3(-0.5, -0.5, 0), max: Vec3(0.5, 0.5, 1), empty: true)

    /// Centre and radius of the sphere around the box. A degenerate box still gets a usable radius.
    public var sphere: (center: Vec3, radius: Double) {
        ((min + max) * 0.5, Swift.max(SceneMath.length(max - min) / 2, 1e-4))
    }
}

/// Where the person is looking from. Angles in degrees.
public struct SceneCamera: Equatable, Sendable {
    public var target = Vec3(0, 0, 0.5)
    public var distance = 4.0
    public var azimuth = SceneView.iso.azimuth
    public var elevation = SceneView.iso.elevation
    public var orthographic = false

    public init() {}

    public var basis: OrbitBasis { OrbitBasis(target: target, distance: distance, azimuth: azimuth, elevation: elevation) }

    /// How far back an orbiting camera must be for a sphere of `radius` to stay in frame from any angle.
    public static func frameDistance(radius: Double, aspect: Double, margin: Double = 1.15) -> Double {
        let halfVertical = SceneProjection.fovY / 2
        let halfHorizontal = atan(tan(halfVertical) * aspect)
        return (radius / sin(Swift.min(halfVertical, halfHorizontal))) * margin
    }

    /// Put the whole of `bounds` in frame, keeping the viewing direction.
    public mutating func frame(_ bounds: SceneBounds, aspect: Double) {
        let (center, radius) = bounds.sphere
        target = center
        distance = SceneCamera.frameDistance(radius: radius, aspect: aspect)
    }

    public mutating func snap(to view: SceneView) {
        azimuth = view.azimuth
        elevation = view.elevation
        orthographic = view.orthographic
    }

    /// A one-finger drag, in points. Orbiting leaves a named parallel view for
    /// an ordinary perspective one.
    public mutating func orbit(dx: Double, dy: Double) {
        orthographic = false
        azimuth -= dx * 0.4
        elevation = Swift.max(-89.5, Swift.min(89.5, elevation + dy * 0.4))
    }

    /// Slide the target across the screen plane by a drag in points, in a view `viewHeight` points tall.
    public mutating func pan(dx: Double, dy: Double, viewHeight: Double) {
        let basis = self.basis
        let perPoint = (2 * distance * tan(SceneProjection.fovY / 2)) / Swift.max(1, viewHeight)
        target = target + basis.right * (-dx * perPoint) + basis.up * (dy * perPoint)
    }

    /// A pinch: `scale` above one spreads the fingers and comes closer.
    public mutating func zoom(scale: Double) {
        guard scale.isFinite, scale > 1e-6 else { return }
        distance = Swift.max(1e-6, Swift.min(1e9, distance / scale))
    }

    /// The view and projection for a frame `aspect` wide, holding everything
    /// within `sceneRadius` of the target in the depth range.
    public func viewProjection(aspect: Double, sceneRadius: Double, depth: ClipDepth) -> (basis: OrbitBasis, matrix: Mat4) {
        let basis = self.basis
        let reach = Swift.max(sceneRadius, 1e-3) * 2.5
        let near = Swift.max(distance - reach, distance * 0.01)
        let far = distance + reach
        let halfHeight = distance * tan(SceneProjection.fovY / 2)
        let projection = orthographic
            ? SceneProjection.orthographic(halfWidth: halfHeight * aspect, halfHeight: halfHeight, near: distance - reach, far: far, depth: depth)
            : SceneProjection.perspective(fovY: SceneProjection.fovY, aspect: aspect, near: near, far: far, depth: depth)
        return (basis, projection * basis.viewMatrix)
    }

    /// The line of sight through a point of the view: `x` and `y` from the top
    /// left, in the same units as `width` and `height`.
    public func ray(x: Double, y: Double, width: Double, height: Double) -> (origin: Vec3, direction: Vec3) {
        let basis = self.basis
        let aspect = width / Swift.max(1, height)
        let nx = (x / Swift.max(1, width)) * 2 - 1
        let ny = 1 - (y / Swift.max(1, height)) * 2
        let half = tan(SceneProjection.fovY / 2)
        if orthographic {
            let halfHeight = distance * half
            // From well behind the eye: a parallel view has no near side.
            let origin = basis.eye + basis.right * (nx * halfHeight * aspect) + basis.up * (ny * halfHeight) + basis.back * 1e6
            return (origin, basis.back * -1)
        }
        let direction = basis.back * -1 + basis.right * (nx * half * aspect) + basis.up * (ny * half)
        return (basis.eye, SceneMath.normalize(direction))
    }
}

/// The engine's light, which rides with the camera: a key up and to the left,
/// and a fill from the right.
public struct SceneLight: Equatable, Sendable {
    public var key: Vec3
    public var fill: Vec3
    public var toEye: Vec3

    public init(_ basis: OrbitBasis) {
        toEye = basis.back
        key = SceneMath.normalize(basis.back * 0.65 + basis.up * 0.60 + basis.right * -0.45)
        fill = SceneMath.normalize(basis.back * 0.50 + basis.right * 0.80 + basis.up * -0.20)
    }
}

/// The ground grid at Z = 0 around a box, plus the world axes through the
/// origin where the origin is in range. Same spacing and extent as the engine
/// draws, so a grid square means the same length here as in a render the agent
/// was shown.
public struct SceneGrid: Equatable, Sendable {
    public struct Axis: Equatable, Sendable {
        /// Linear RGB.
        public var color: [Float]
        public var points: [Float]
    }

    public var step: Double
    /// Line segments, two points each, x, y, z.
    public var lines: [Float]
    public var axes: [Axis]
    public var min: Vec3
    public var max: Vec3

    /// 1, 2 or 5 times a power of ten, nearest to `value`: the engine's rule.
    public static func niceNumber(_ value: Double) -> Double {
        // In single precision, as the engine computes it: 0.15 / 0.1 is exactly
        // on the 1.5 boundary there and a hair under it in doubles, and the two
        // would disagree about whether a 1.2 m table gets a 10 cm grid or a 20 cm one.
        let v = Double(Float(value))
        let power = Double(Float(pow(10, log10(v).rounded(.down))))
        let fraction = Double(Float(v / power))
        return (fraction < 1.5 ? 1 : fraction < 3.5 ? 2 : fraction < 7.5 ? 5 : 10) * power
    }

    public init(around bounds: SceneBounds) {
        let lo = bounds.min, hi = bounds.max
        let extent = Double(Float(Swift.max(hi.x - lo.x, hi.y - lo.y, hi.z - lo.z, 1e-3)))
        let step = SceneGrid.niceNumber(extent / 8)
        let pad = extent * 0.25
        let x0 = ((lo.x - pad) / step).rounded(.down) * step
        let x1 = ((hi.x + pad) / step).rounded(.up) * step
        let y0 = ((lo.y - pad) / step).rounded(.down) * step
        let y1 = ((hi.y + pad) / step).rounded(.up) * step

        var lines: [Float] = []
        // A box a script made can be any size; the grid is a few dozen lines or none.
        let countX = ((x1 - x0) / step).rounded()
        let countY = ((y1 - y0) / step).rounded()
        if countX.isFinite, countY.isFinite, countX <= 4096, countY <= 4096 {
            for i in 0...Int(countX) {
                let x = x0 + Double(i) * step
                if abs(x) < step * 0.01 { continue } // the Y axis goes here
                lines += [Float(x), Float(y0), 0, Float(x), Float(y1), 0]
            }
            for j in 0...Int(countY) {
                let y = y0 + Double(j) * step
                if abs(y) < step * 0.01 { continue } // the X axis goes here
                lines += [Float(x0), Float(y), 0, Float(x1), Float(y), 0]
            }
        }

        var axes: [Axis] = []
        if y0 <= 0, y1 >= 0 { axes.append(Axis(color: [0.75, 0.08, 0.08], points: [Float(x0), 0, 0, Float(x1), 0, 0])) }
        if x0 <= 0, x1 >= 0 { axes.append(Axis(color: [0.10, 0.50, 0.10], points: [0, Float(y0), 0, 0, Float(y1), 0])) }
        if x0 <= 0, x1 >= 0, y0 <= 0, y1 >= 0 {
            axes.append(Axis(color: [0.10, 0.20, 0.80], points: [0, 0, 0, 0, 0, Float(Swift.max(hi.z, step))]))
        }

        self.step = step
        self.lines = lines
        self.axes = axes
        min = Vec3(x0, y0, 0)
        max = Vec3(x1, y1, 0)
    }

    /// "20 cm", "1 m": a length the way the engine's renders label it.
    public static func formatLength(_ metres: Double) -> String {
        func number(_ value: Double) -> String {
            let rounded = (value * 10000).rounded() / 10000
            return rounded == rounded.rounded() && abs(rounded) < 1e15 ? String(Int(rounded)) : String(rounded)
        }
        if metres < 0.01 { return "\(number(metres * 1000)) mm" }
        if metres < 1 { return "\(number(metres * 100)) cm" }
        return "\(number(metres)) m"
    }
}
