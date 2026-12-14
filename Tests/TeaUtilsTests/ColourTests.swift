import TeaUtilsCore
import Testing

/// mac-utils' `ColourTests`, ported.
@Suite struct ColourTests {
    @Test func formats() {
        let c = RGB(r: 255, g: 128, b: 0)
        #expect(ColourFormat.hex.format(c) == "#FF8000")
        #expect(ColourFormat.rgb.format(c) == "rgb(255, 128, 0)")
        #expect(ColourFormat.hsl.format(c) == "hsl(30, 100%, 50%)")
        #expect(ColourFormat.json.format(c) == ##"{"hex":"#FF8000","r":255,"g":128,"b":0}"##)
        #expect(ColourFormat.hsl.format(RGB(r: 128, g: 128, b: 128)) == "hsl(0, 0%, 50%)")
    }

    @Test func textContrast() {
        #expect(RGB(r: 255, g: 255, b: 255).prefersDarkText)
        #expect(!RGB(r: 0, g: 0, b: 0).prefersDarkText)
        #expect(RGB(r: 255, g: 255, b: 0).prefersDarkText)
        #expect(!RGB(r: 0, g: 0, b: 200).prefersDarkText)
    }

    @Test func hexPadsAndHueWraps() {
        #expect(RGB(r: 1, g: 2, b: 255).hex == "#0102FF")
        // A hue just under 360 rounds to 0, never to 360.
        #expect(ColourFormat.hsl.format(RGB(r: 255, g: 0, b: 0)) == "hsl(0, 100%, 50%)")
        #expect(ColourFormat.hsl.format(RGB(r: 255, g: 0, b: 1)) == "hsl(0, 100%, 50%)")
    }
}
