# 超分辨率 GLSL 着色器来源与许可

本目录内的 `.glsl` 文件取自以下上游，仅随 Windows 播放器的超分功能使用。除 ArtCNN 为适配 mpv `vo=libmpv` 将最后一个 `Depth-To-Space` pass 的 `//!COMPONENTS 4` 改为 `//!COMPONENTS 1` 外，未做其他修改：

- **ArtCNN**（MIT License，Copyright (c) 2024 João Chrisóstomo）
  - 上游：https://github.com/Artoriuz/ArtCNN （commit `0837e5326e710f49e2ab0a8d995da0708047442e`）
  - 文件：`ArtCNN_C4F16.glsl`、`ArtCNN_C4F32.glsl`（最后一个 `Depth-To-Space` pass 的 `//!COMPONENTS` 改为 1，避免 `vo=libmpv` 拒绝覆盖 LUMA 并刷错误日志）
  - 许可全文：`LICENSE-ArtCNN.txt`

- **Anime4K**（MIT License，Copyright (c) 2019-2021 bloc97）
  - 上游：https://github.com/bloc97/Anime4K （commit `7684e9586f8dcc738af08a1cdceb024cc184f426`）
  - 文件：`Anime4K_Clamp_Highlights.glsl`、`Anime4K_Restore_CNN_M.glsl`、`Anime4K_Restore_CNN_VL.glsl`（取自 `glsl/Restore/`）与 `Anime4K_Upscale_CNN_x2_S.glsl`、`Anime4K_Upscale_CNN_x2_VL.glsl`（取自 `glsl/Upscale/`）
  - 许可全文：`LICENSE-Anime4K.txt`

- **FSRCNNX (HelpSeeker)**（MIT License，Copyright (c) 2016 Drake Levy）
  - 上游：https://github.com/HelpSeeker/FSRCNN-TensorFlow
  - 文件：`FSRCNNX_x2_16-0-4-1_distort.glsl`，Release `1.2_distort`
  - 许可全文：`LICENSE-FSRCNNX-HelpSeeker.txt`

- **FSRCNNX (igv)**（LGPL-3.0-or-later，Copyright (C) 2017-2021 igv）
  - 上游：https://github.com/igv/FSRCNN-TensorFlow
  - 文件：`FSRCNNX_x2_8-0-4-1.glsl`，Release `1.1`
  - 许可全文：`LICENSE-FSRCNNX-igv.txt`
