# 共享素材：characters/textures

用途：按 MPFB 资产名命名的去重纹理，VRAM 压缩、≤ 2K

常见来源：项目脚本生成（MPFB）。规则见 [docs/ASSETS.md](../../../../../docs/ASSETS.md#共享素材库) 与 [总索引](../../CREDITS.md)。

输入来自 [MakeHuman 官方系统素材包](https://static.makehumancommunity.org/assets/assetpacks/makehuman_system_assets.html)，系统素材的 CC0 声明署名为 Data Collection AB、Joel Palmius、Jonas Hauquier。
使用 Blender 4.5.3 LTS、MPFB 2.0.18，命令为 `blender --background --python tools/blender/make_character.py -- skate 0`。

| 文件 | 来源类型 | 原始页面 / 生成脚本 | 资产 ID / 标题 | 作者 | 许可 | 下载日期 | 原始文件名与 SHA-256 | 加工步骤（脚本 + 参数） |
|---|---|---|---|---|---|---|---|---|
| `eyebrow001_diffuse.png` | 项目生成 | `tools/blender/make_character.py` | eyebrow001 | MakeHuman Community | CC0-1.0 | 不适用，从已有官方素材包生成 | `eyebrow001.png` `9940f7d0b1b223709a19b05156ba6f6e9e4dbdbced02d7574f4d51d72c58967b` | 导出 PNG，补充 diffuse 后缀 |
| `eyelashes01_diffuse.png` | 项目生成 | `tools/blender/make_character.py` | eyelashes01 | MakeHuman Community | CC0-1.0 | 不适用，从已有官方素材包生成 | `eyelashes01.png` `4b69c0fff2648874460e9caf80c31413c444218a5c50afebc425aeaa65484a35` | 导出 PNG，补充 diffuse 后缀 |
| `male_casualsuit06_diffuse.png` | 项目生成 | `tools/blender/make_character.py` | male_casualsuit06 | MakeHuman Community | CC0-1.0 | 不适用，从已有官方素材包生成 | `male_casualsuit06_diffuse.png` `e9a581e0d4eb64c7a031886f2faf109a4703a3046a5fcc97ea9ce9112e99a344` | 导出颜色 PNG |
| `male_casualsuit06_normal.png` | 项目生成 | `tools/blender/make_character.py` | male_casualsuit06 | MakeHuman Community | CC0-1.0 | 不适用，从已有官方素材包生成 | `male_casualsuit06_normal.png` `ccdbf48a86eb922f5ccf38a7d3dc9de8828a6460c687eb84dacf8315d079a343` | 导出法线 PNG |
| `rs_darkbrown_eye.png` | 项目生成 | `tools/blender/make_character.py` | brown | MakeHuman Community | CC0-1.0 | 不适用，从已有官方素材包生成 | `brown_eye.png` `4659691c7295ad6206c78b003e5fd0e5f91dcd53032fa914a229bb48cabe424b` | 沿用原滑板的虹膜与红色区域改色，导出 PNG |
| `shoes05_diffuse.png` | 项目生成 | `tools/blender/make_character.py` | shoes05 | MakeHuman Community | CC0-1.0 | 不适用，从已有官方素材包生成 | `shoes05_diffuse.png` `7fe5ea2600f6578cdf017da3392ae13aedabea8e8cc1dd6302a8f57e8fb7e5af` | 导出颜色 PNG |
| `short02_diffuse.png` | 项目生成 | `tools/blender/make_character.py` | short02 | MakeHuman Community | CC0-1.0 | 不适用，从已有官方素材包生成 | `short02_diffuse.png` `47fe33831a3929567c733356dd66243116e05df2ace1f884ddca0080b728229f` | 导出带透明度的颜色 PNG |
| `young_caucasian_male_diffuse.png` | 项目生成 | `tools/blender/make_character.py` | young_caucasian_male | MakeHuman Community | CC0-1.0 | 不适用，从已有官方素材包生成 | `young_lightskinned_male_diffuse.png` `862a26e335e958b70534cb5f0d7c47ef30ab148a56c42b3e9da969cf76f12963` | 导出颜色 PNG，使用皮肤资产 ID 命名 |

- 外部 CC0（ambientCG、Kenney 等）：填原始页面 URL、作者、下载日期、原始文件名与 SHA-256，并在
  `docs/THIRD_PARTY.md` 增加该来源一节。
- 项目脚本生成：脚本放 `tools/blender/`；写清输入素材（逐个来源）、Blender / MPFB 版本、命令与参数。
  输入全为 CC0 的记 `CC0-1.0`；含项目原创几何 / 着色器的记 `MIT AND CC0-1.0`，并在
  `tools/asset_policy.json` 里为这个目录加一条更窄的前缀规则（放在 `game/assets/shared/` 之前）。
- 不收 CC-BY / CC-BY-SA / “royalty free” / 来源不明的素材，不含真实商标。
