# Third-party notices

SquadDive includes or downloads the following third-party software and models. Each is used under its own license, reproduced
or linked below.

## Bundled in this repository

### ThinkingOrbsKit

`app/Vendor/ThinkingOrbsKit`: the animated agent orbs. MIT License, Copyright (c) 2026 Jakub Antalik. The full license is in
[app/Vendor/ThinkingOrbsKit/LICENSE](app/Vendor/ThinkingOrbsKit/LICENSE).

### Service logos

`app/Resources/Logos`: small pictures of the services SquadDive can connect to and the authors of the skills it lists, taken from
their own sites and used only to identify them. The names and logos are trademarks of their owners, who have not endorsed
SquadDive, and they are not covered by SquadDive's license.

### Memory graph view

`app/Resources/MemoryGraph/graph.js` is a minified bundle built from `app/Web/memory-graph` by
`app/Web/memory-graph/build.sh`. It contains these libraries, all under the MIT License:

| Library | Version | Copyright |
|---|---|---|
| [sigma](https://github.com/jacomyal/sigma.js) | 3.0.3 | (C) 2013-2025 Alexis Jacomy, Guillaume Plique, Benoît Simard |
| [graphology](https://github.com/graphology/graphology) | 0.26.0 | (c) 2016-2021 Guillaume Plique |
| graphology-communities-louvain | 2.0.2 | (c) 2017-2021 Guillaume Plique |
| graphology-indices | 0.17.1 | (c) 2020-2021 Guillaume Plique |
| graphology-layout-forceatlas2 | 0.10.1 | (c) 2016-2021 Guillaume Plique |
| graphology-layout-noverlap | 0.4.2 | (c) 2016-2021 Guillaume Plique |
| graphology-utils | 2.5.2 | (c) 2017-2021 Guillaume Plique |
| [mnemonist](https://github.com/Yomguithereal/mnemonist) | 0.39.8 | (c) 2016 Guillaume Plique |
| obliterator | 2.0.5 | (c) 2017-2021 Guillaume Plique |
| pandemonium | 2.4.1 | (c) 2017-2020 Guillaume Plique |
| [events](https://github.com/browserify/events) | 3.3.0 | Joyent, Inc. and other Node contributors |

The MIT License text that applies to each of them:

```
Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation
files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy,
modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## Fetched at build time

### FluidAudio

[FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.5, a Swift package for on-device speech on the Neural
Engine. Apache License 2.0.

It brings two more works into the app:

- [text-processing-rs](https://github.com/FluidInference/text-processing-rs) (NemoTextProcessing), Apache License 2.0. It is
  built from [NVIDIA NeMo Text Processing](https://github.com/NVIDIA/NeMo-text-processing), Apache License 2.0, and from the
  libraries listed in FluidAudio's
  [NemoTextProcessing-LICENSE.md](https://github.com/FluidInference/FluidAudio/blob/main/ThirdPartyLicenses/NemoTextProcessing-LICENSE.md).
- [fastcluster](https://danifold.net/fastcluster.html), under this license:

```
Copyright:
  * Until package version 1.1.23: © 2011 Daniel Müllner <https://danifold.net>
  * All changes from version 1.1.24 on: © Google Inc. <https://www.google.com>
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

  * Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
  * Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## Downloaded at runtime

These models are downloaded through FluidAudio the first time a voice feature is used. They are not part of this
repository; each is governed by the license on its model card.

| Model | Used for | License |
|---|---|---|
| NVIDIA Parakeet TDT (Core ML conversion by FluidInference) | Push-to-talk and wake-word transcription | CC-BY-4.0 |
| NVIDIA Parakeet realtime end-of-utterance model (Core ML conversion by FluidInference) | Live mode streaming transcription | See the model card |
| Phonon 31m voice (Core ML conversion by FluidInference) | Spoken replies | See the model card |
| Kokoro 82M by hexgrad (Core ML conversion by FluidInference) | Spoken replies, only when downloaded in Settings | Apache-2.0 |

These are downloaded from GitHub and Hugging Face when Qwen3 is chosen in Settings › General, each checked against a fixed SHA-256:

| Component | Used for | License |
|---|---|---|
| sherpa-onnx 2.0.4 (`libsherpa-onnx-c-api.dylib`), © the k2-fsa authors | Runs Qwen3-ASR | Apache-2.0 |
| ONNX Runtime (`libonnxruntime.dylib`), © Microsoft Corporation | Used by sherpa-onnx | MIT |
| Qwen3-ASR 0.6B by Alibaba Cloud (ONNX conversion for sherpa-onnx) | Transcription in languages Parakeet doesn't know | Apache-2.0 |

The header `app/Vendor/SherpaOnnx/include/sherpa-onnx-c-api.h` is part of this repository, with its license next to it.
