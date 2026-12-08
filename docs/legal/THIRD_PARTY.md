# Third-party attributions

Stickreate includes original code and ports of ideas from the projects below.
Each entry states what was used and under which license.

## StikSound

- Project: StikSound
- Source: https://github.com/SilverFeit/StikSound
- License: MIT OR Apache-2.0
- Copyright: Copyright (c) 2026 StikSound Contributors

Used in `Stickreate/Services/Sound`:

- The loudest-window idea (20 ms energy blocks, 5 s and 10 s windows, sliding
  sum, earliest-wins tie rule) in `SoundLoudestWindow.swift`. The silence guard
  and leading-silence measurement are Stickreate additions.
- The 10 ms anti-click ramp-out constant and the trim-to-window approach in
  `SoundTrimPlan.swift` and `SoundAudioRenderer.swift`.
- MP4 profile ideas: square 1:1 output, H.264 High AutoLevel, AAC mono, and the
  100 ms / 10 s duration bounds in `SoundMP4Exporter.swift` and
  `SoundMP4Math.swift`.

We ported the algorithms, constants and output profile ideas. No StikSound
source code was copied. The Swift implementation, the Ogg Opus muxer, the
editor and the bundle metadata are original to Stickreate.

The project is dual-licensed. Stickreate uses the MIT option:

```
MIT License

Copyright (c) 2026 StikSound Contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

The Apache-2.0 alternative is available at
https://www.apache.org/licenses/LICENSE-2.0. Stickreate does not use it.

## Apple frameworks

AVFoundation, Core Graphics, Core Media and SwiftUI are used under Apple's SDK
license terms. No third-party audio or video dependency is bundled for the
sound feature. SDWebImage, SDWebImageWebPCoder, libwebp and ZIPFoundation are
already attributed by their own licenses in the app bundle and are not modified
here.
