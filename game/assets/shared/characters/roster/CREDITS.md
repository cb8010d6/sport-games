# 共享素材：characters/roster

用途：`roster.json` 记录 avatar 0–3 的阵容身份，各项目用同一份体型、肤色及头部素材配置。

常见来源：项目脚本生成（MPFB）。规则见 [docs/ASSETS.md](../../../../../docs/ASSETS.md#共享素材库) 与 [总索引](../../CREDITS.md)。

沿用滑板原有 rider0–3 的参数。贴图与人体素材来自 [MakeHuman 官方系统素材包](https://static.makehumancommunity.org/assets/assetpacks/makehuman_system_assets.html)。

| 文件 | 来源类型 | 原始页面 / 生成脚本 | 资产 ID / 标题 | 作者 | 许可 | 下载日期 | 原始文件名与 SHA-256 | 加工步骤（脚本 + 参数） |
|---|---|---|---|---|---|---|---|---|
| `roster.json` | 项目配置 | `tools/blender/make_skaters.py` | rider0–3 → avatar 0–3 | Regina Sports 贡献者、MakeHuman Community | CC0-1.0 | 不适用，沿用仓库配置 | `tools/blender/make_skaters.py` 的 `VARIANTS` 与官方系统素材 ID | 提取身份字段，由 `tools/blender/make_character.py` 读取 |

- 外部 CC0（ambientCG、Kenney 等）：填原始页面 URL、作者、下载日期、原始文件名与 SHA-256，并在
  `docs/THIRD_PARTY.md` 增加该来源一节。
- 项目脚本生成：脚本放 `tools/blender/`；写清输入素材（逐个来源）、Blender / MPFB 版本、命令与参数。
  输入全为 CC0 的记 `CC0-1.0`；含项目原创几何 / 着色器的记 `MIT AND CC0-1.0`，并在
  `tools/asset_policy.json` 里为这个目录加一条更窄的前缀规则（放在 `game/assets/shared/` 之前）。
- 不收 CC-BY / CC-BY-SA / “royalty free” / 来源不明的素材，不含真实商标。
