<img alt="Dusklapse splash" src=".github/splash.webp" />
<p align="center">
  <a href="https://github.com/gr3enk/NegativeInverter/releases"><img src="https://img.shields.io/github/v/release/gr3enk/NegativeInverter?color=f3607b" alt="Release"></a>
  <img src="https://img.shields.io/badge/license-MIT-green.svg" alt="License">
</p>

# Negative Inverter

Lightweight and Easy-to-use Lightroom Classic plug-in for macOS and Windows that turns camera-scanned negatives into positives. Afterwards you keep
editing in the Develop module as usual, and all sliders work in their normal direction.

Lightroom's own tone curve can invert a negative too, but then many sliders run backwards. This plug-in
inverts the raw data instead, removes the orange mask and saves the result as a new DNG next to the original.

<img src=".github/preview.webp" alt="Preview">

## Installation

1. Install the free [Adobe DNG Converter](https://helpx.adobe.com/camera-raw/using/adobe-dng-converter.html).
2. Download `NegativeInverter-<version>.zip` from the [latest release](../../releases/latest) and unpack it.
3. Move `NegativeInverter.lrplugin` to a permanent place. Lightroom remembers its path.
4. In Lightroom Classic, open **File › Plug-in Manager › Add** and choose `NegativeInverter.lrplugin`.

## Usage

1. Select your negatives. Ideally crop them roughly to the frame first, the crop is carried over.
2. Choose **File › Plug-in Extras › Invert Negative**, or on macOS press ⌃⌥N once
   the [keyboard shortcut](docs/settings.md#keyboard-shortcut) is set up.
3. `<name>-positive.dng` appears next to the original and is stacked with it.

On macOS, be online when you invert the first photo after a download: the system then checks the notarization of the plug-in's
helper program with Apple.

All options are explained in [Settings](docs/settings.md).

A more detailed Getting Started Guide can be found [here](docs/usage.md).

## Limitations

- Raw files and DNGs only, no JPEGs or TIFFs. Do not select slides, they would be inverted too.
- The original stays unchanged. Of its develop settings, only the crop is carried over.
- Do not use lens corrections on the positive, because light falloff is inverted there as well.

## Development

Building, testing and releasing are described in [Development](docs/development.md).

## License

[MIT](LICENSE)
