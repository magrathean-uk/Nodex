# App Store screenshots for 2027.1.0

The iOS 27 design release. Eight iPhone 6.9-inch (1320 x 2868) and eight iPad 13-inch (2064 x 2752)
screenshots, framed without captions, as the 6.x listing was.

- `raw/`: opaque PNG captures at the native simulator size, picked from the tour that
  `NodexUITests/MarketingScreenshotTests.swift` captures in demo mode (synthetic server, no account or
  connection data). Simulators: iPhone 17 Pro Max and iPad Pro 13-inch (M5), iOS 27.2, with the status
  bar fixed at 9:41.
- `asc_out/iphone`, `asc_out/ipad`: the App Store Connect upload set. `asc_out/_framed` holds the
  device-framed images on their own, and `asc_upload.json` gives the upload order.

Rebuild and check, from this folder:

```sh
ASC_SCREENS_FRAMES_BIN=<frames CLI> asc-screens --config asc-screens.json
asc-screens --check asc_out/iphone
asc-screens --check asc_out/ipad
```

The iPad set uses the connection-details step in slot 8, because the authentication step is captured
with the iPad keyboard open. These screenshots are uploaded with the 2027.1.0 release, not before.
