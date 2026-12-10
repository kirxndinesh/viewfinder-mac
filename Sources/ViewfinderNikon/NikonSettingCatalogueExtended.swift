import Foundation

/// The rest of the ZR's settings: every code the RED study lists that the core catalogue doesn't.
///
/// Names follow Nikon's menu wording where the setting has a menu item, otherwise a plain
/// description. Formats come from how the camera encodes each value (ISO, EV in sixths or
/// thousandths, f-number × 100, focal length × 100, Kelvin, shutter speed); a setting whose
/// options are the camera's own list shows them as the camera's numbers until their names are
/// sourced. Notes say when the camera lets a setting change, in our words.
extension NikonSettingCatalogue {
    static let extended: [NikonSetting] = [
        // Movie exposure
        NikonSetting(0xD0AE, "Maximum sensitivity (movie Auto ISO)", .exposure, .iso,
                     note: "Used while Auto ISO control is on"),
        NikonSetting(0xD1AB, "Exposure compensation (movie)", .exposure, .thousandthsEV),
        NikonSetting(0xD1AF, "Metering (movie)", .exposure,
                     note: "Changes only in video mode, while the exposure meter is on"),
        NikonSetting(0x0001_D010, "Aperture lock (movie)", .exposure),
        NikonSetting(0x0001_D032, "High-frequency flicker reduction (movie)", .exposure,
                     note: "Needs the shutter type set to shutter speed"),
        NikonSetting(0x0001_D01B, "Extended shutter speeds, mode M (movie)", .exposure,
                     note: "Needs the shutter type set to shutter speed"),
        NikonSetting(0xD055, "ISO sensitivity step value", .exposure),
        NikonSetting(0x0001_D01F, "ISO step in mode M (movie)", .exposure),
        NikonSetting(0xD056, "EV steps for exposure control", .exposure),
        NikonSetting(0xD05A, "Fine-tune optimal exposure: matrix metering", .exposure, .sixthsEV),
        NikonSetting(0xD05B, "Fine-tune optimal exposure: center-weighted", .exposure, .sixthsEV),
        NikonSetting(0xD05C, "Fine-tune optimal exposure: spot metering", .exposure, .sixthsEV),
        NikonSetting(0xD239, "Fine-tune optimal exposure: highlight-weighted", .exposure, .sixthsEV),
        NikonSetting(0xD034, "Flicker reduction (movie)", .exposure),
        NikonSetting(0x0001_D03D, "Flicker reduction shutter speed in use", .exposure, reportOnly: true),
        NikonSetting(0xD105, "AE lock", .exposure, note: "On while exposure is locked on the camera", reportOnly: true),

        // White balance
        NikonSetting(0xD21C, "Preset manual slot (movie)", .whiteBalance,
                     note: "Applies when white balance is Preset manual"),
        NikonSetting(0xD211, "Auto white balance type (movie)", .whiteBalance),
        NikonSetting(0xD214, "Fluorescent type (movie)", .whiteBalance),
        NikonSetting(0xD12F, "Auto white balance lock", .whiteBalance,
                     note: "While it's on, the movie white balance can't change", reportOnly: true),
        NikonSetting(0xD234, "Preset manual protection (0xD234)", .whiteBalance),
        NikonSetting(0xD141, "Auto white balance type (photo)", .whiteBalance),
        NikonSetting(0xD14F, "Fluorescent type (photo)", .whiteBalance),
        NikonSetting(0xD150, "Fine-tune: Choose color temperature (photo)", .whiteBalance, .whiteBalanceTune),
        NikonSetting(0xD01F, "Preset manual slot (photo)", .whiteBalance),

        // Movie picture
        NikonSetting(0xD236, "High ISO NR (movie)", .picture),
        NikonSetting(0xD20F, "Image area (movie)", .picture, note: "Changes only with H.264 or ProRes 422 HQ"),
        NikonSetting(0x0001_D044, "Digital flicker reduction (movie)", .picture),
        NikonSetting(0x0001_D01A, "Portrait impression balance (movie)", .picture,
                     note: "Not available with N-Log"),

        // Recording
        NikonSetting(0xD06C, "File number sequence", .recording),
        NikonSetting(0xD15B, "Storage folder in use", .recording, reportOnly: true),

        // Focus (movie)
        NikonSetting(0xD17D, "AF speed: when to apply", .focus),
        NikonSetting(0x0001_D03F, "MF subject detection area (movie)", .focus),
        NikonSetting(0x0001_D016, "Focus point lock (movie)", .focus),
        NikonSetting(0x0001_D048, "Custom wide-area AF C1 size (movie)", .focus),
        NikonSetting(0x0001_D049, "Custom wide-area AF C2 size (movie)", .focus),
        NikonSetting(0x0001_D014, "AF when subject not detected (movie)", .focus),
        NikonSetting(0x0001_D05F, "Product review mode", .focus),
        NikonSetting(0xD04F, "Focus point wrap-around", .focus),
        NikonSetting(0x0001_D0A1, "AF-C focus display", .focus),
        NikonSetting(0xD0CD, "Save focus position", .focus),
        NikonSetting(0xD104, "AF lock", .focus, note: "On while focus is locked on the camera", reportOnly: true),

        // Lens corrections and zoom
        NikonSetting(0xD23F, "Diffraction compensation (movie)", .lens, note: "Not available with RAW video"),
        NikonSetting(0xD23E, "Vignette control (movie)", .lens),
        NikonSetting(0xD0BC, "Auto distortion control (movie)", .lens,
                     note: "Some lenses always correct distortion"),
        NikonSetting(0x0001_D033, "Hi-Res Zoom", .lens, note: "Not available with RAW video"),
        NikonSetting(0x0001_D071, "Hi-Res Zoom with power zoom", .lens),
        NikonSetting(0xD0E1, "Lens attached", .lens, reportOnly: true),
        NikonSetting(0xD0E7, "Lens type (Z mount)", .lens, reportOnly: true),
        NikonSetting(0xD0E2, "Lens type (F mount)", .lens, reportOnly: true),
        NikonSetting(0xD0E6, "Lens maximum aperture at longest focal length", .lens, .fNumber, reportOnly: true),
        NikonSetting(0xD09C, "Retractable lens warning", .lens, note: "On when the lens is retracted", reportOnly: true),

        // Audio
        NikonSetting(0x0001_D067, "OZO Audio", .audio, note: "Built-in microphone, H.265 or H.264 only"),
        NikonSetting(0x0001_D068, "OZO Audio directivity", .audio, note: "Needs OZO Audio on"),
        NikonSetting(0xD0AC, "Frequency response", .audio),
        NikonSetting(0x0001_D069, "OZO Audio self-recording priority", .audio),
        NikonSetting(0x0001_D072, "Recording start and stop sound", .audio),

        // Status
        NikonSetting(0xD1BA, "Camera monitor off", .status, reportOnly: true),
        NikonSetting(0x0001_D004, "Orientation sensor (movie)", .status),
        NikonSetting(0xD1B2, "Information display error", .status, reportOnly: true),
        NikonSetting(0xD10C, "USB speed", .status, reportOnly: true),
        NikonSetting(0xD12E, "Connection path", .status, reportOnly: true),
        NikonSetting(0xD10E, "Camera orientation", .status, reportOnly: true),
        NikonSetting(0xD1B8, "Live view on the camera", .status, reportOnly: true),
        NikonSetting(0xD1A2, "Live view to the app", .status, reportOnly: true),
        NikonSetting(0xD1BB, "Live-view picture ready", .status, reportOnly: true),

        // Photo exposure
        NikonSetting(0xD0B4, "ISO sensitivity (photo, extended)", .photo, .iso),
        NikonSetting(0xD16A, "Auto ISO control (modes other than P, S, A, M)", .photo),
        NikonSetting(0xD183, "Maximum sensitivity (photo Auto ISO)", .photo, .iso),
        NikonSetting(0xD164, "Minimum shutter speed (photo Auto ISO)", .photo, .shutterSpeed),
        NikonSetting(0xD1F4, "Minimum shutter speed fine-tune (photo Auto ISO)", .photo, .signedNumber),
        NikonSetting(0x500D, "Exposure time (photo)", .photo, .exposureTime),
        NikonSetting(0xD109, "Flexible program", .photo, .signedNumber),
        NikonSetting(0xD1B0, "Exposure display", .photo, reportOnly: true),
        NikonSetting(0xD0BE, "Remaining exposure time", .photo, reportOnly: true),

        // Photo image and card
        NikonSetting(0xD032, "Color space", .photo),
        NikonSetting(0xD14E, "Active D-Lighting (photo)", .photo),
        NikonSetting(0xD0F7, "Vignette control (photo)", .photo),
        NikonSetting(0xD0BA, "Diffraction compensation (photo)", .photo),
        NikonSetting(0xD0F8, "Auto distortion control (photo)", .photo),
        NikonSetting(0xD148, "Secondary slot function", .photo),
        NikonSetting(0xD119, "Secondary slot JPEG size", .photo),
        NikonSetting(0xD1B4, "Buffer space (shots)", .photo, reportOnly: true),
        NikonSetting(0x0001_D012, "Shutter sound", .photo),
        NikonSetting(0xD092, "Auto image rotation", .photo),
        NikonSetting(0xD138, "Vibration reduction (photo)", .photo),
        NikonSetting(0x0001_D019, "Portrait impression balance (photo)", .photo),
        NikonSetting(0x0001_D01D, "Set Picture Control (HLG)", .photo),
        NikonSetting(0xD070, "High ISO NR (photo)", .photo),
        NikonSetting(0x0001_D017, "Skin softening (photo)", .photo),
        NikonSetting(0x0001_D031, "High-frequency flicker reduction (photo)", .photo),
        NikonSetting(0xD069, "Max. continuous release", .photo),
        NikonSetting(0xD08A, "Empty slot release lock", .photo),
        NikonSetting(0xD09F, "Matrix metering: face detection", .photo),
        NikonSetting(0xD059, "Center-weighted area", .photo),
        NikonSetting(0xD068, "Continuous low-speed frame rate", .photo),
        NikonSetting(0xD06A, "Exposure delay mode", .photo),
        NikonSetting(0xD16E, "Extended shutter speeds, mode M (photo)", .photo),
        NikonSetting(0xD112, "Shutter speed lock (photo)", .photo),
        NikonSetting(0xD113, "Aperture lock (photo)", .photo),

        // Photo focus
        NikonSetting(0x0001_D03E, "MF subject detection area (photo)", .photoFocus),
        NikonSetting(0xD048, "AF-C priority selection", .photoFocus),
        NikonSetting(0xD049, "AF-S priority selection", .photoFocus),
        NikonSetting(0xD08D, "Focus points used", .photoFocus),
        NikonSetting(0x0001_D015, "Focus point lock (photo)", .photoFocus),
        NikonSetting(0x0001_D046, "Custom wide-area AF C1 size (photo)", .photoFocus),
        NikonSetting(0x0001_D047, "Custom wide-area AF C2 size (photo)", .photoFocus),
        NikonSetting(0xD046, "AF tracking sensitivity (photo)", .photoFocus),

        // Display and viewing (photo live view)
        NikonSetting(0xD17B, "View mode (photo Lv)", .display),
        NikonSetting(0x0001_D036, "Show effects of settings", .display),
        NikonSetting(0x0001_D007, "Adjust for ease of viewing", .display),
        NikonSetting(0x0001_D008, "Ease of viewing: white balance", .display),
        NikonSetting(0x0001_D009, "Ease of viewing: color temperature", .display, .kelvin),
        NikonSetting(0x0001_D00A, "Ease of viewing: white balance fine-tune", .display),
        NikonSetting(0x0001_D00B, "Ease of viewing: Picture Control", .display),
        NikonSetting(0x0001_D00C, "Ease of viewing: shadows", .display),
        NikonSetting(0x0001_D00E, "Starlight view (photo Lv)", .display),

        // Bracketing, HDR, pixel shift and release modes
        NikonSetting(0xD0C0, "Bracketing", .bracketing),
        NikonSetting(0xD078, "Auto bracketing set", .bracketing),
        NikonSetting(0xD0C2, "Exposure bracketing: shots", .bracketing),
        NikonSetting(0xD0C1, "Exposure bracketing: increment", .bracketing),
        NikonSetting(0xD0C5, "White balance bracketing: shots", .bracketing),
        NikonSetting(0xD0C4, "White balance bracketing: increment", .bracketing),
        NikonSetting(0xD0C6, "ADL bracketing: shots", .bracketing),
        NikonSetting(0xD0C7, "ADL bracketing: amount", .bracketing),
        NikonSetting(0xD079, "Bracketing in mode M", .bracketing),
        NikonSetting(0xD07A, "Bracketing order", .bracketing),
        NikonSetting(0xD0C3, "Bracketing: shots in the set", .bracketing, reportOnly: true),
        NikonSetting(0x0001_D011, "Silent mode", .bracketing),
        NikonSetting(0x0001_D002, "Special shooting mode in use", .bracketing, reportOnly: true),
        NikonSetting(0x0001_D025, "Pre-release capture: pre-release burst", .bracketing),
        NikonSetting(0x0001_D026, "Pre-release capture: post-release burst", .bracketing),
        NikonSetting(0xD130, "HDR overlay", .bracketing),
        NikonSetting(0xD132, "HDR overlay: HDR strength", .bracketing),
        NikonSetting(0xD133, "HDR overlay: save individual pictures", .bracketing),
        NikonSetting(0x0001_D045, "Pixel shift shooting", .bracketing),
        NikonSetting(0x0001_D04E, "Pixel shift: number of shots", .bracketing),
        NikonSetting(0x0001_D04F, "Pixel shift: delay", .bracketing),
        NikonSetting(0x0001_D050, "Pixel shift: interval", .bracketing),
        NikonSetting(0x0001_D051, "Pixel shift in progress", .bracketing, reportOnly: true),
        NikonSetting(0x0001_D062, "Dehaze", .bracketing),
        NikonSetting(0x0001_D063, "Dehaze strength", .bracketing),

        // Flash
        NikonSetting(0xD075, "Flash shutter speed", .flash, .shutterSpeed),
        NikonSetting(0xD126, "Flash compensation (camera)", .flash, .signedNumber),
        NikonSetting(0xD118, "Exposure comp. for flash", .flash),
        NikonSetting(0xD180, "Flash burst priority", .flash),
        NikonSetting(0xD199, "Maximum sensitivity with flash (Auto ISO)", .flash),
        NikonSetting(0xD1C5, "Auto ISO with flash: subject", .flash),
        NikonSetting(0xD106, "FV lock", .flash, reportOnly: true),
        NikonSetting(0xD120, "Flash unit attached", .flash, reportOnly: true),
        NikonSetting(0xD121, "Flash ready", .flash, reportOnly: true),
        NikonSetting(0xD122, "Flash unit type", .flash, reportOnly: true),
        NikonSetting(0xD124, "Flash compensation (flash unit)", .flash, .signedNumber, reportOnly: true),
        NikonSetting(0xD125, "Flash unit mode", .flash, reportOnly: true),
        NikonSetting(0xD12D, "Repeating flash", .flash, reportOnly: true),
        NikonSetting(0xD1ED, "Wireless flash ready", .flash, reportOnly: true),

        // Copyright and comments
        NikonSetting(0xD072, "Copyright information: artist", .metadata, .text),
        NikonSetting(0xD073, "Copyright information: copyright", .metadata, .text),
        NikonSetting(0xD053, "Attach copyright information", .metadata),
        NikonSetting(0xD090, "Image comment", .metadata, .text),
        NikonSetting(0xD091, "Attach comment", .metadata),
        NikonSetting(0xD060, "IPTC preset", .metadata),
    ]
}
