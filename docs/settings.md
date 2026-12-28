# Settings

**File › Plug-in Extras › Invert Negative** (or **Library › Plug-in Extras**) opens the dialog. The plug-in
remembers your choices. **Invert Negative (Last Settings)** starts right away with the remembered choices.

| Setting | Values | Default |
| --- | --- | --- |
| [Film](#film) | Color negative, Black & white | Color negative |
| [Color balance](#color-balance) | Each photo individually, Shared across the selection | Each photo individually |
| [Ignore margin](#ignore-margin) | 0–30 % | 10 % |
| [Stack the positive with the original](#when-done) | on, off | on |
| [Open in the Develop module](#when-done) | on, off | on |

## Film

- **Color negative** removes the orange mask and balances the contrast of the three dye layers individually.
- **Black & white** uses the same contrast for all channels and switches the positive to Lightroom's black &
  white treatment.

## Color balance

- **Each photo individually** measures film base, contrast and white balance for every photo. This is the best
  choice for single photos and for selections with different films.
- **Shared across the selection (same roll)** measures all selected photos first and uses the median for all of
  them. Colors stay consistent, and photos with a dominant color, such as a sunset, keep their mood. Brightness
  is still set per photo. Only select photos of the same roll that were scanned with the same light and camera
  settings. This takes a little longer, because every photo is read twice.

The setting is unavailable if only one photo is selected. Your choice for whole rolls is kept.

## Ignore margin

The measurement must only see the picture. Sprocket holes, the light source and the film holder would distort
color and brightness. This setting excludes a margin on each side, in percent of the image size.

- Increase it if the scan shows a lot of film holder or background.
- It does not crop the positive, it only affects the measurement.
- If a photo is **cropped in Lightroom, the crop is used instead** and this setting has no effect on it.

## When done

- **Stack the positive with the original** groups both files in Lightroom, with the positive on top.
- **Open in the Develop module** selects the new positives and switches to Develop.

## What is carried over

| From the original | To the positive |
| --- | --- |
| Crop, straightening and rotation | yes |
| Title, caption, rating, color label, keywords | yes |
| Camera data such as date and exposure | yes |
| Selected collections | yes, the positive is added to them |
| Exposure, white balance and all other develop settings | no, they were made for the negative |

Files are never overwritten. Inverting a photo again creates `<name>-positive-2.dng` and so on. Files that end in
`-positive` are skipped.

## Keyboard shortcut

Lightroom plug-ins cannot register shortcuts themselves. On **macOS**, the system can assign one to the menu command. Quit
Lightroom, run this once in Terminal, then start Lightroom again:

```sh
defaults write com.adobe.LightroomClassicCC7 NSUserKeyEquivalents -dict-add "   Invert Negative" "^~n"
```

The three leading spaces are required because Lightroom indents plug-in commands. `^` is Control, `~` Option,
`@` Command and `$` Shift.

**Windows** has no such feature. You need a tool such as AutoHotkey there, or use the menu.

## Troubleshooting

| Message | Solution |
| --- | --- |
| Adobe DNG Converter is missing | Install it into the default folder (macOS: Applications, Windows: `C:\Program Files\Adobe`). |
| The helper program is missing | Download the plug-in again. If you use the source code, run `scripts/build.sh` (macOS) or `scripts/build-windows.sh`. On Windows, antivirus software may have removed `bin\neginvert.exe`. |
| Analysis or Inversion failed: status … | The system probably blocks the helper program. macOS: go online and try again, so that its notarization can be checked. Windows: allow `bin\neginvert.exe` in your antivirus software. |
| Did not create a file | The raw file is damaged, or your DNG Converter is too old for the camera. |
| Analysis area is too small | The crop is tiny. Enlarge it. |
