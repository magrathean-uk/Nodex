# Screenshots

The three device-framed images that the main [README](../../README.md#screenshots) shows. They come from the App Store
set of 2027.1.0 and hold demo data only.

Nothing else of a store set is tracked, because every retake would stay in the history for good. Raw captures, upload
sets and preview videos are kept outside the repository, and `.gitignore` covers them here. The complete 2027.1.0 set and
the 4.0 set are at the tag `v2027.1.0`:

```sh
git archive --output <folder>/screenshots.tar v2027.1.0 artifacts
```

## Making a store set

1. Take the captures with `NodexUITests/MarketingScreenshotTests.swift` in demo mode, on an iPhone 6.9-inch
   (1320 x 2868) and an iPad 13-inch (2064 x 2752) simulator with the status bar fixed at 9:41. The
   [release smoke checklist](../../QA/ReleaseSmokeChecklist.md#store-assets) has the export command.
2. In a folder outside the repository, put the chosen opaque PNG files into `raw/iphone` and `raw/ipad`, and copy
   `asc-screens.json` from here beside `raw`. In that folder run:

   ```sh
   ASC_SCREENS_FRAMES_BIN=<frames CLI> asc-screens --config asc-screens.json
   asc-screens --check asc_out/iphone
   asc-screens --check asc_out/ipad
   ```

   `asc_out/iphone` and `asc_out/ipad` are the upload set, `asc_out/_framed` holds the framed images, and
   `asc_upload.json` gives the upload order.
3. When the screens in the main README have changed, replace the images here under the same names.
