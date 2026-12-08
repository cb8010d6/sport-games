# 共享素材：characters/outfits

用途：每个项目和 avatar 一份完整的 `<sport>/avatar<N>.gltf` 与 `.bin`，包含身体、服装、头发、眼睛及骨架。

常见来源：项目脚本生成（MPFB）。规则见 [docs/ASSETS.md](../../../../../docs/ASSETS.md#共享素材库) 与 [总索引](../../CREDITS.md)。

输入来自 [MakeHuman 官方系统素材包](https://static.makehumancommunity.org/assets/assetpacks/makehuman_system_assets.html)和 [MPFB 核心素材](https://static.makehumancommunity.org/mpfb/faq/use_in_closed_source.html)。
系统素材的 CC0 声明署名为 Data Collection AB、Joel Palmius、Jonas Hauquier。样例使用 Blender 4.5.3 LTS、MPFB 2.0.18。
复现命令为 `blender --background --python tools/blender/make_character.py -- skate 0`。按阵容塑形、拟合服装并烘焙遮罩后，只对服装、鞋和头发应用 LOD0 三角面上限，最后导出骨架和外置共享贴图。头发、眉毛和睫毛以 0.35 的透明度阈值裁切，其余表面按不透明材质导出。

| 文件 | 来源类型 | 原始页面 / 生成脚本 | 资产 ID / 标题 | 作者 | 许可 | 下载日期 | 原始文件名与 SHA-256 | 加工步骤（脚本 + 参数） |
|---|---|---|---|---|---|---|---|---|
| `skate/avatar0.gltf` | 项目生成 | `tools/blender/make_character.py` | skate / avatar0 | MakeHuman Community | CC0-1.0 | 不适用，从已有官方素材包生成 | `base.obj`、`game_engine`、`young_caucasian_male`、`low-poly`、`brown`、`eyebrow001`、`eyelashes01`、`short02`、`male_casualsuit06`、`shoes05` | 上述命令输出的 glTF 描述与材质 |
| `skate/avatar0.bin` | 项目生成 | `tools/blender/make_character.py` | skate / avatar0 | MakeHuman Community | CC0-1.0 | 不适用，从已有官方素材包生成 | 与 `skate/avatar0.gltf` 同一组输入 | 上述命令输出的几何和骨架缓冲区，29,992 个三角面 |

- 外部 CC0（ambientCG、Kenney 等）：填原始页面 URL、作者、下载日期、原始文件名与 SHA-256，并在
  `docs/THIRD_PARTY.md` 增加该来源一节。
- 项目脚本生成：脚本放 `tools/blender/`；写清输入素材（逐个来源）、Blender / MPFB 版本、命令与参数。
  输入全为 CC0 的记 `CC0-1.0`；含项目原创几何 / 着色器的记 `MIT AND CC0-1.0`，并在
  `tools/asset_policy.json` 里为这个目录加一条更窄的前缀规则（放在 `game/assets/shared/` 之前）。
- 不收 CC-BY / CC-BY-SA / “royalty free” / 来源不明的素材，不含真实商标。

## 关节对比图

对比图由 Godot 4.7.2 在相同灯光、机位和挥杆进度下渲染，两行使用同一组已发行的高尔夫角色模型。改前为 `dev` 的 `119a00b` 关节实现。图中角色来自 MakeHuman CC0 素材，姿态代码与图版排版采用 MIT，使用项目自带字体。 [前后对比](../../../../../docs/screenshots/character-joints-poses.jpg) · [人物素材来源](../../../../../docs/THIRD_PARTY.md#makehuman-characters) · [字体来源](../../../fonts/CREDITS.md)
