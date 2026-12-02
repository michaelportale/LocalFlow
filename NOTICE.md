# Third-party notices

LocalFlow itself is MIT licensed (see [LICENSE](LICENSE)). It uses the following third-party components.

| Component | Use | License |
| --- | --- | --- |
| [FluidAudio](https://github.com/FluidInference/FluidAudio) 0.18.2 (Swift package, pinned in `Package.resolved`) | Runs the Parakeet speech model on-device | Apache-2.0 (per the repository's GitHub license metadata) |
| [Parakeet TDT 0.6B v2](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) by NVIDIA, as the Core ML conversion [FluidInference/parakeet-tdt-0.6b-v2-coreml](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml) | Speech recognition model, downloaded at runtime; not included in this repository | CC-BY-4.0 per both model cards' metadata. See the model cards for the authoritative terms and attribution. |

Apple's Speech framework and its on-device speech model are part of macOS and are not distributed with LocalFlow.

Wispr Flow is a product and trademark of its respective owner. LocalFlow is not affiliated with, endorsed by, or sponsored by Wispr Flow; it is mentioned only because the benchmark can import the author's own dictation history from it.
