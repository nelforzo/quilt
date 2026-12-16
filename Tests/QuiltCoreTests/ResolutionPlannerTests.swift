import Testing
@testable import QuiltCore

@Suite struct ResolutionPlannerTests {
    private let landscape4K = PixelSize(width: 3840, height: 2160)
    private let landscape1080 = PixelSize(width: 1920, height: 1080)
    private let landscape720 = PixelSize(width: 1280, height: 720)

    @Test func resolutionSettingOrderTitlesAndTargets() {
        #expect(ResolutionSetting.allCases.map(\.title) == ["Max", "1080p", "720p", "480p"])
        #expect(ResolutionSetting.allCases.map(\.targetShortSide) == [nil, 1080, 720, 480])
    }

    @Test func displaySizeAppliesQuarterTurns() {
        #expect(
            ResolutionPlanner.displaySize(naturalWidth: 1920, naturalHeight: 1080, quarterTurns: 0)
                == PixelSize(width: 1920, height: 1080)
        )
        #expect(
            ResolutionPlanner.displaySize(naturalWidth: 1920, naturalHeight: 1080, quarterTurns: 1)
                == PixelSize(width: 1080, height: 1920)
        )
        #expect(
            ResolutionPlanner.displaySize(naturalWidth: 1920, naturalHeight: 1080, quarterTurns: 2)
                == PixelSize(width: 1920, height: 1080)
        )
        #expect(
            ResolutionPlanner.displaySize(naturalWidth: 1920, naturalHeight: 1080, quarterTurns: 3)
                == PixelSize(width: 1080, height: 1920)
        )
        #expect(
            ResolutionPlanner.displaySize(naturalWidth: 1920, naturalHeight: 1080, quarterTurns: -1)
                == PixelSize(width: 1080, height: 1920)
        )
        #expect(
            ResolutionPlanner.displaySize(naturalWidth: 1920, naturalHeight: 1080, quarterTurns: 4)
                == PixelSize(width: 1920, height: 1080)
        )
    }

    @Test func displaySizeRoundsOddDimensionsDownToEven() {
        #expect(
            ResolutionPlanner.displaySize(naturalWidth: 1919, naturalHeight: 1079)
                == PixelSize(width: 1918, height: 1078)
        )
        #expect(
            ResolutionPlanner.displaySize(naturalWidth: 1, naturalHeight: 1)
                == PixelSize(width: 2, height: 2)
        )
        #expect(
            ResolutionPlanner.displaySize(naturalWidth: 1920, naturalHeight: 1081, quarterTurns: 1)
                == PixelSize(width: 1080, height: 1920)
        )
    }

    @Test func maxCanvas() {
        #expect(ResolutionPlanner.maxCanvas(forDisplaySizes: []) == nil)
        #expect(
            ResolutionPlanner.maxCanvas(forDisplaySizes: [landscape1080, landscape720, landscape4K])
                == landscape4K
        )
        #expect(
            ResolutionPlanner.maxCanvas(forDisplaySizes: [
                PixelSize(width: 1080, height: 1920),
                PixelSize(width: 1920, height: 1080),
                landscape720,
            ]) == PixelSize(width: 1920, height: 1080)
        )
        #expect(
            ResolutionPlanner.maxCanvas(forDisplaySizes: [
                PixelSize(width: 720, height: 1280),
                PixelSize(width: 1080, height: 1920),
            ]) == PixelSize(width: 1080, height: 1920)
        )
    }

    @Test func maxCanvasNormalizesOddSizes() {
        #expect(
            ResolutionPlanner.maxCanvas(forDisplaySizes: [
                PixelSize(width: 1919, height: 1079),
                landscape720,
            ]) == PixelSize(width: 1918, height: 1078)
        )
    }

    @Test func outputCanvasExamples() {
        let cases: [(PixelSize, ResolutionSetting, PixelSize)] = [
            (landscape4K, .max, PixelSize(width: 3840, height: 2160)),
            (landscape4K, .p1080, PixelSize(width: 1920, height: 1080)),
            (landscape4K, .p720, PixelSize(width: 1280, height: 720)),
            (landscape4K, .p480, PixelSize(width: 854, height: 480)),

            (PixelSize(width: 1440, height: 1080), .max, PixelSize(width: 1440, height: 1080)),
            (PixelSize(width: 1440, height: 1080), .p1080, PixelSize(width: 1440, height: 1080)),
            (PixelSize(width: 1440, height: 1080), .p720, PixelSize(width: 960, height: 720)),
            (PixelSize(width: 1440, height: 1080), .p480, PixelSize(width: 640, height: 480)),

            (PixelSize(width: 1080, height: 1920), .max, PixelSize(width: 1080, height: 1920)),
            (PixelSize(width: 1080, height: 1920), .p1080, PixelSize(width: 1080, height: 1920)),
            (PixelSize(width: 1080, height: 1920), .p720, PixelSize(width: 720, height: 1280)),
            (PixelSize(width: 1080, height: 1920), .p480, PixelSize(width: 480, height: 854)),

            (PixelSize(width: 2560, height: 1080), .max, PixelSize(width: 2560, height: 1080)),
            (PixelSize(width: 2560, height: 1080), .p1080, PixelSize(width: 2560, height: 1080)),
            (PixelSize(width: 2560, height: 1080), .p720, PixelSize(width: 1706, height: 720)),
            (PixelSize(width: 2560, height: 1080), .p480, PixelSize(width: 1138, height: 480)),

            (PixelSize(width: 640, height: 360), .max, PixelSize(width: 640, height: 360)),
            (PixelSize(width: 640, height: 360), .p1080, PixelSize(width: 640, height: 360)),
            (PixelSize(width: 640, height: 360), .p720, PixelSize(width: 640, height: 360)),
            (PixelSize(width: 640, height: 360), .p480, PixelSize(width: 640, height: 360)),
        ]

        for (maxCanvas, setting, expected) in cases {
            #expect(
                ResolutionPlanner.outputCanvas(maxCanvas: maxCanvas, setting: setting) == expected,
                "max \(maxCanvas) at \(setting.title)"
            )
        }
    }

    @Test func outputCanvasNeverUpscales() {
        let canvas = PixelSize(width: 1280, height: 720)
        #expect(ResolutionPlanner.outputCanvas(maxCanvas: canvas, setting: .p1080) == canvas)
        #expect(ResolutionPlanner.outputCanvas(maxCanvas: canvas, setting: .max) == canvas)
    }

    @Test func outputCanvasNormalizesOddMaxCanvas() {
        #expect(
            ResolutionPlanner.outputCanvas(
                maxCanvas: PixelSize(width: 1919, height: 1079),
                setting: .max
            ) == PixelSize(width: 1918, height: 1078)
        )
    }

    @Test func outputCanvasRoundsToNearestEven() {
        #expect(
            ResolutionPlanner.outputCanvas(
                maxCanvas: PixelSize(width: 1918, height: 1078),
                setting: .p720
            ) == PixelSize(width: 1282, height: 720)
        )
    }

    @Test func outputDimensionsAreAlwaysEvenAndPositive() {
        let sources = [
            PixelSize(width: 1918, height: 1078),
            PixelSize(width: 2560, height: 1080),
            PixelSize(width: 1080, height: 1920),
            PixelSize(width: 3840, height: 2160),
            PixelSize(width: 4096, height: 2160),
            PixelSize(width: 2048, height: 858),
        ]
        for source in sources {
            for setting in ResolutionSetting.allCases {
                let output = ResolutionPlanner.outputCanvas(maxCanvas: source, setting: setting)
                #expect(output.width % 2 == 0, "\(source) at \(setting.title)")
                #expect(output.height % 2 == 0, "\(source) at \(setting.title)")
                #expect(output.shortSide >= 2)
                #expect(output.width <= source.width)
                #expect(output.height <= source.height)
            }
        }
    }
}
