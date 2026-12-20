import CoreGraphics
import Foundation
@testable import LaunchpadAwakenerSpringboardCore
import Testing

/// The parameter tables against what `NSGlassEffectView` itself set up in a key window: every sampled shape, light
/// and dark, on 27.2.1 (26B131) and 26.6.2 (25G83), read on 2026-12-20. `GlassActiveReadings.json` holds the
/// readings as they were printed — the backdrop, every input of its `glassBackground` filter, the field's output
/// effect, and the highlight layer above it — turned into JSON by the script in
/// `Documentations/Internal/LaunchpadReplica.md`, 「自搭玻璃」.
@Suite("Glass readings")
struct SpringboardGlassReadingsTests {
    /// One shape's readings.
    struct Reading: CustomTestStringConvertible, Sendable {
        let operatingSystemMajorVersion: Int
        let size: CGSize
        let appearance: SpringboardGlassLayer.Appearance
        let backdropScale: Double
        let backdropMarginWidth: Double
        let fieldSmoothness: Double
        let outputMinimum: Double
        let outputMaximum: Double
        let filterInputs: [String: ReadValue]
        let highlightSmoothness: Double
        let highlightColorMatrix: [Double]
        let highlightColorMatrixClamp: Double
        let highlightEffect: [String: ReadValue]

        var testDescription: String {
            "macOS \(operatingSystemMajorVersion) \(Int(size.width))×\(Int(size.height)) \(appearance)"
        }
    }

    /// A value as it was printed.
    enum ReadValue: Sendable, Equatable {
        case number(Double)
        case flag(Bool)
        case color([Double])
        case size([Double])

        init?(_ object: Any) {
            guard let dictionary = object as? [String: Any], let (kind, value) = dictionary.first else { return nil }
            switch kind {
            case "number": guard let number = value as? Double else { return nil }; self = .number(number)
            case "flag": guard let flag = value as? Bool else { return nil }; self = .flag(flag)
            case "color": guard let components = value as? [Double] else { return nil }; self = .color(components)
            case "size": guard let components = value as? [Double] else { return nil }; self = .size(components)
            default: return nil
            }
        }

        /// Whether `input` is this value: numbers to the precision a `float` input prints with, colours to the
        /// four decimals they print with.
        func matches(_ input: SpringboardGlassParameters.Input) -> Bool {
            switch (self, input) {
            case let (.number(read), .number(table)):
                SpringboardGlassReadingsTests.isClose(read, table)
            case let (.flag(read), .flag(table)):
                read == table
            case let (.color(read), .color(red, green, blue, alpha)):
                zip(read, [red, green, blue, alpha]).allSatisfy { abs($0 - $1) < 1e-4 } && read.count == 4
            case let (.size(read), .size(width, height)):
                read == [width, height]
            default:
                false
            }
        }
    }

    /// Where 27's table deliberately departs from its readings, to match 26 and Apple's pictures: the filter's
    /// dark edge is off (its colour bias 0), and the highlight takes 26's shape. Checked against 26's table instead.
    static let departingFilterInputsOn27: Set<String> = ["inputKeyFillHighlightColorBias"]
    static let departingHighlightPropertiesOn27: Set<String> = ["keyAngle", "fillAngle", "keySpread", "fillSpread", "curvature"]

    static func isClose(_ read: Double, _ table: Double) -> Bool {
        abs(read - table) <= 1e-6 * max(1, abs(read))
    }

    static let readings: [Reading] = {
        guard
            let url = Bundle.module.url(forResource: "GlassActiveReadings", withExtension: "json"),
            let data = try? Data(contentsOf: url),
            let versions = (try? JSONSerialization.jsonObject(with: data)) as? [String: [[String: Any]]]
        else { return [] }
        return versions.sorted { $0.key < $1.key }.flatMap { version, samples in
            samples.compactMap { sample -> Reading? in
                guard
                    let operatingSystemMajorVersion = Int(version),
                    let width = sample["width"] as? Double, let height = sample["height"] as? Double,
                    let appearanceName = sample["appearance"] as? String,
                    let backdrop = sample["backdrop"] as? [String: Double],
                    let field = sample["field"] as? [String: Double],
                    let inputs = sample["inputs"] as? [String: Any],
                    let highlight = sample["highlight"] as? [String: Any],
                    let highlightEffect = highlight["effect"] as? [String: Any],
                    let colorMatrix = highlight["colorMatrix"] as? [Double]
                else { return nil }
                return Reading(
                    operatingSystemMajorVersion: operatingSystemMajorVersion,
                    size: CGSize(width: width, height: height),
                    appearance: appearanceName == "dark" ? .dark : .light,
                    backdropScale: backdrop["scale"] ?? .nan,
                    backdropMarginWidth: backdrop["marginWidth"] ?? .nan,
                    fieldSmoothness: field["smoothness"] ?? .nan,
                    outputMinimum: field["minimum"] ?? .nan,
                    outputMaximum: field["maximum"] ?? .nan,
                    filterInputs: inputs.compactMapValues(ReadValue.init),
                    highlightSmoothness: highlight["smoothness"] as? Double ?? .nan,
                    highlightColorMatrix: colorMatrix,
                    highlightColorMatrixClamp: highlight["colorMatrixClamp"] as? Double ?? .nan,
                    highlightEffect: highlightEffect.compactMapValues(ReadValue.init)
                )
            }
        }
    }()

    @Test("the fixture holds every sampled shape: 11 sizes, light and dark, on 26 and 27")
    func fixtureHoldsEverySample() {
        #expect(Self.readings.count(where: { $0.operatingSystemMajorVersion == 27 }) == 22)
        #expect(Self.readings.count(where: { $0.operatingSystemMajorVersion == 26 }) == 22)
    }

    @Test("the table is NSGlassEffectView's in a key window, input for input", arguments: readings)
    func tableEqualsReadings(_ reading: Reading) throws {
        let parameters = try #require(SpringboardGlassParameters.regular(
            appearance: reading.appearance,
            shapeSize: reading.size,
            operatingSystemMajorVersion: reading.operatingSystemMajorVersion
        ))

        #expect(Self.isClose(reading.backdropScale, parameters.backdropScale))
        #expect(Self.isClose(reading.backdropMarginWidth, parameters.backdropMarginWidth), "margin \(parameters.backdropMarginWidth), read \(reading.backdropMarginWidth)")
        #expect(Self.isClose(reading.fieldSmoothness, parameters.smoothness))
        #expect(Self.isClose(reading.outputMinimum, parameters.outputMinimum))
        #expect(Self.isClose(reading.outputMaximum, parameters.outputMaximum), "maximum \(parameters.outputMaximum), read \(reading.outputMaximum)")
        // The same inputs, none more and none fewer.
        #expect(Set(parameters.filterInputs.keys) == Set(reading.filterInputs.keys))
        for (inputName, readValue) in reading.filterInputs.sorted(by: { $0.key < $1.key }) {
            let input = parameters.filterInputs[inputName]
            if reading.operatingSystemMajorVersion == 27, Self.departingFilterInputsOn27.contains(inputName) {
                #expect(input == .number(0), "\(inputName) is meant to be off on 27, not \(String(describing: input))")
                continue
            }
            #expect(input.map(readValue.matches) == true, "\(inputName): table \(String(describing: input)), read \(readValue)")
        }
    }

    @Test("the highlight is NSGlassEffectView's in a key window, property for property", arguments: readings)
    func highlightEqualsReadings(_ reading: Reading) throws {
        let parameters = try #require(SpringboardGlassParameters.regular(
            appearance: reading.appearance,
            shapeSize: reading.size,
            operatingSystemMajorVersion: reading.operatingSystemMajorVersion
        ))
        let highlight = try #require(parameters.highlight)
        let isDeparting = reading.operatingSystemMajorVersion == 27
        let shapeOf26 = try #require(SpringboardGlassParameters.regular(appearance: reading.appearance, shapeSize: reading.size, operatingSystemMajorVersion: 26)?.highlight)

        if isDeparting {
            #expect(highlight.smoothness == shapeOf26.smoothness)
        } else {
            #expect(Self.isClose(reading.highlightSmoothness, highlight.smoothness))
        }
        // Read to the four decimals the filter prints its matrix with.
        #expect(highlight.colorMatrix.map(Double.init).map { ($0 * 10000).rounded() } == reading.highlightColorMatrix.map { ($0 * 10000).rounded() })
        #expect(Self.isClose(reading.highlightColorMatrixClamp, highlight.colorMatrixClamp))
        let effectProperties = Self.effectProperties(of: highlight)
        // 26's effect has no diffuse scales; the table leaves them out there.
        #expect(Set(effectProperties.keys) == Set(reading.highlightEffect.keys))
        let propertiesOf26 = Self.effectProperties(of: shapeOf26)
        for (propertyName, readValue) in reading.highlightEffect.sorted(by: { $0.key < $1.key }) {
            let property = effectProperties[propertyName]
            if isDeparting, Self.departingHighlightPropertiesOn27.contains(propertyName) {
                #expect(property == propertiesOf26[propertyName], "\(propertyName) is meant to be 26's on 27")
                continue
            }
            #expect(property.map(readValue.matches) == true, "\(propertyName): table \(String(describing: property)), read \(readValue)")
        }
    }

    /// The highlight's effect properties by the names the effect has them under.
    static func effectProperties(of highlight: SpringboardGlassParameters.Highlight) -> [String: SpringboardGlassParameters.Input] {
        var properties: [String: SpringboardGlassParameters.Input] = [
            "keyColor": highlight.keyColor,
            "fillColor": highlight.fillColor,
            "keyHeight": .number(highlight.keyHeight),
            "keyAngle": .number(highlight.keyAngle),
            "keySpread": .number(highlight.keySpread),
            "keyAmount": .number(highlight.keyAmount),
            "fillHeight": .number(highlight.fillHeight),
            "fillAngle": .number(highlight.fillAngle),
            "fillSpread": .number(highlight.fillSpread),
            "fillAmount": .number(highlight.fillAmount),
            "keyHeightScale": .number(highlight.keyHeightScale),
            "keyHeightOffset": .number(highlight.keyHeightOffset),
            "keySpreadScale": .number(highlight.keySpreadScale),
            "keySpreadOffset": .number(highlight.keySpreadOffset),
            "fillHeightScale": .number(highlight.fillHeightScale),
            "fillHeightOffset": .number(highlight.fillHeightOffset),
            "fillSpreadScale": .number(highlight.fillSpreadScale),
            "fillSpreadOffset": .number(highlight.fillSpreadOffset),
            "curvature": .number(highlight.curvature),
            "global": .flag(highlight.isGlobal),
        ]
        if let diffuse = highlight.diffuseScales {
            properties["diffuseHeightScale"] = .number(diffuse.height)
            properties["diffuseAmountScale"] = .number(diffuse.amount)
            properties["diffuseSpreadScale"] = .number(diffuse.spread)
        }
        return properties
    }
}
