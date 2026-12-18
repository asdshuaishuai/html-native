# spikes/png — 纯 MoonBit PNG 解码器校验（M2）

被测实现：`engine/render/png.mbt`（`@render.Image::from_png(bytes : Bytes) -> Image?`）。
测试：`engine/render/png_wbtest.mbt`（17 个 native 测试 / 15 个 wasm 测试，其中 11 个原有 render 测试不变）。
本目录只放夹具生成/校验脚本与说明，不含二进制资产。

## 复现

```bash
# 1) 重新生成夹具与 PIL 期望值（写入 engine/render/png_wbtest.mbt 的 generated 区块，并 moonfmt）
python3 spikes/png/gen_fixtures.py

# 2) 跑测试（从 engine/ 目录）
cd engine
moon test --target native ./render     # 17 passed（含真实资产 + 性能）
moon test --target wasm ./render       # 15 passed（wasm 运行时验证真实三色棋盘 PNG + 全部夹具）
moon check --target wasm ./render      # 0 errors / 0 warnings
moon build --target wasm --release     # 整 engine 构建通过（含 render 的 zlib 依赖）

# 可选：native release 基准（本机 mimalloc 缺失时需 system allocator）
MOONBIT_ALLOCATOR=system moon test --target native --release ./render
```

或直接 `bash spikes/png/run.sh`。

## 支持矩阵（`Image::from_png`）

| 维度 | 支持 | 返回 `None` |
|---|---|---|
| 颜色类型 | 6 RGBA、2 RGB、0 灰度、4 灰度+alpha、3 调色板（均 8-bit） | 1/2/4-bit、16-bit、未知类型 |
| 过滤 | 0 None、1 Sub、2 Up、3 Average、4 Paeth | 其它过滤值 |
| 隔行 | 非隔行（interlace=0） | Adam7（interlace=1） |
| tRNS | 调色板 alpha 表（长度 ≤ 调色板项数）；灰度/RGB 透明色 → alpha=0 | 灰度/RGB 长度非法；RGBA/GA 带 tRNS |
| 块 | IHDR / PLTE / tRNS / IDAT（≥1，可多块、允许 0 长块）/ IEND；未知 ancillary 跳过 | 未知 critical、IHDR 非首块/重复、PLTE/tRNS 重复或非法、缺 IEND、IDAT 在 IHDR 前 |
| 完整性 | 每块 CRC32 + zlib Adler-32 + 解压后长度精确匹配 | 签名/CRC/Adler/过滤/调色板索引越界/截断/多/少扫描线 |
| 上限 | 单边 ≤ 8192；解压扫描线、输出 RGBA、IDAT 压缩数据各 ≤ 64 MiB | 超限（在分配/解压前拒绝） |

输出与 `color.mbt` 口径一致：RGBA8 **非预乘**、行主序、行 0 在顶部；任何错误返回 `None`，不 panic。
实现依赖 `moonbitlang/core/compress/zlib`（core 实验包；`engine/render/moon.pkg` 已声明
`allow-experimental-packages`）；native 与 wasm 均实测可用。IEND 之后的尾随字节被忽略；IDAT 分块可
非连续（宽松）；不校验 PLTE 对灰度/真彩的可选建议调色板。

## 测试覆盖

- **内嵌合法夹具 11 个**（`gen_fixtures.py` 手工构造 chunk，PIL 反解交叉校验）：
  `rgba_filters`（8×5，5 行分别用过滤 0–4）、`rgb_filters`（5×4，行 0 用 Paeth 边界）、`gray_basic`、
  `gray_alpha`、`palette_trns`、`palette_basic`、`rgb_trns`、`gray_trns`、`multi_idat_ancillary`
  （4 个 IDAT + `tEXt`/私有 ancillary）、`rgba_1x1`、`rgba_zero_idat`（0 长 IDAT 分块）。
- **非法夹具 28 个**：空/垃圾/仅签名、截断（文件/块内）、缺 IEND、坏 CRC、坏 zlib、zlib 截断、坏 Adler、
  坏过滤 5、扫描线偏短/偏长、Adam7、16-bit、未知 critical、调色板缺 PLTE/索引越界/tRNS 过长、
  灰度 tRNS 长度非法、RGBA 带 tRNS、尺寸 0/超 8192、扫描线超 64 MiB（8192² RGBA）、
  输出超 64 MiB（5000² 灰度）、IDAT 在 IHDR 前、重复 IHDR、无 IDAT。
- **真实资产 12/12**：宽高、抽样像素（含部分透明与全透明像素）、以及**整图 RGBA 字节 FNV-1a 64
  哈希**均与 Python PIL 一致（逐字节等价，不只是抽样）。
- **wasm 运行时**：`three-checker.png`（478 B）字节内嵌，随夹具在 `moon test --target wasm` 中解码并校验
  全图哈希；zlib 解压、过滤与颜色转换在 wasm 上实际执行通过。
- CRC32 参考向量（`"123456789"` → `0xCBF43926`）。

## 真实资产验证结果（PIL 对照，全图哈希一致）

| 资产 | 尺寸 | PIL mode | 文件大小 | FNV-1a 64（解码 RGBA） |
|---|---|---|---|---|
| `examples/assets/avatar-a.png` | 256×256 | RGBA | 6,704 B | `0xBB5D11E4C319EC25` |
| `examples/assets/avatar-k.png` | 256×256 | RGBA | 8,105 B | `0xB8461EB0F5CDACD1` |
| `examples/assets/avatar-m.png` | 256×256 | RGBA | 6,415 B | `0xCFC30C45E812311D` |
| `examples/assets/avatar-r.png` | 256×256 | RGBA | 6,011 B | `0x6D68137F4B6E5E5B` |
| `examples/assets/chart.png` | 320×200 | RGBA | 29,640 B | `0xB5ECCC96EBCB429E` |
| `examples/assets/shot.png` | 320×200 | RGBA | 21,298 B | `0xA1FE7FD250590AEE` |
| `examples/assets/showcase-diva.png` | 340×452 | RGBA | 22,508 B | `0x758D67008E6AC792` |
| `examples/assets/showcase-pet.png` | 340×340 | RGBA | 13,445 B | `0xD9B416C89AD576FC` |
| `examples/assets/three-checker.png` | 128×128 | RGBA | 478 B | `0xC425696F8C867F25` |
| `examples/assets/trace-chart.png` | 400×221 | RGBA | 31,844 B | `0xA53A43E4013F5203` |
| `examples/assets/trace-shot.png` | 274×400 | RGBA | 53,038 B | `0x647750DCE0A0FF82` |
| `examples/assets/miku/miku_pro/runtime/miku_sample_t04.2048/texture_00.png` | 2048×2048 | RGBA | 4,194,650 B | `0x5739B3DEF7B22076` |

12 个示例 PNG 均为 8-bit RGBA、非隔行、无 tRNS；`examples/assets/anim-demo.gif` 不支持（M5）。
仓库其余 PNG（`screenshots/`、`demos/`、`docs/` 等）抽样扫描为 RGBA/RGB 8-bit 非隔行，同在公司支持范围。

## 性能（本机 Apple Silicon，native；`png_wbtest.mbt` benchmark 实测）

| 资产规模 | native debug | native release（`MOONBIT_ALLOCATOR=system`） |
|---|---|---|
| 128×128 `three-checker` | ≈ 2.2 ms | < 0.6 ms（四舍五入 0.0–0.6） |
| 256×256 avatar（4 张） | ≈ 9.6 ms | ≈ 0.6–0.8 ms |
| 320×200 chart/shot | ≈ 10.8–11.6 ms | ≈ 0.6–0.8 ms |
| 340×452 showcase-diva（最大小图） | ≈ 23.6 ms | ≈ 1.8 ms |
| 274×400 trace-shot | ≈ 20.4 ms | ≈ 1.4 ms |
| 2048×2048 miku texture（4.19 Mpx） | ≈ 0.86–0.89 s | ≈ 70 ms |

- 小图（<0.25 Mpx）native release 均 ≤ 2 ms；wasm release 未单测（host 路径会缓存 `Image`，每张只解一次）。
- 2048² debug 约 0.9 s，接入时务必缓存 `Image`（M2 计划如此）；release / wasm 下预计同量级下降。
- 热点：逐字节过滤（含 Paeth）+ 逐像素 RGBA 转换；`zlib` 解压来自 core（v128 路径仅 native/linear-wasm）。
- 内存峰值（2048²）：压缩数据 ~4.2 MB + 原始扫描线 ~16.8 MB + 输出 RGBA ~16.8 MB。

## 已知限制 / 后续

- 不支持 Adam7 隔行（返回 `None`）；不支持 16-bit 与 1/2/4-bit 采样；不支持 APNG 动画（只解首帧 IDAT
  之外的数据会被忽略为 ancillary，实际需 M5/M6 再评估）；不支持 GIF（M5）。
- 不校验 `iCCP`/`gAMA`/`sRGB`/`pHYs` 等色彩管理（直接按 sRGB 假设输出原始采样）。
- 调色板按索引直接取 PLTE；不做伽马/色度校正；tRNS 仅做 alpha=0（不引入半透明 alpha 表之外的行为）。
- 大图（>64 MiB 原始/输出）直接拒绝；如后续需要更大图再调 `PNG_MAX_RAW`。
- 性能可优化点（非必需）：RGBA 直接反过滤写输出、CRC 查表、减少 IDAT 拼接拷贝。
