# 共享关键姿态

| 文件 | 来源类型 | 原始页面 / 生成脚本 | 资产 ID / 标题 | 作者 | 许可 | 下载日期 | 原始文件名与 SHA-256 | 加工步骤（脚本 + 参数） |
|---|---|---|---|---|---|---|---|---|
| `poses.json` | 外部 CC0 加工 | [MakeHuman Community Poses 02](https://static.makehumancommunity.org/assets/assetpacks/poses02.html) | Poses 02 的四个单帧网球姿态 | joachip、punkduck | CC0-1.0 | 2026-10-24（下载缓存时间） | `poses02_cc0.zip`，`2ed179f1837f4ec405074084b616d2678aec337d9538e26e5b5d1261c7fba163` | `tools/blender/convert_poses.py`，命令见下方 |

| 姿态键 | 压缩包内原始文件 |
|---|---|
| `tennis_serve` | `poses/joachip_tennis_serve/joachip_tennis_serve.bvh` |
| `tennis_forehand_volley` | `poses/punkduck_tennis_forehand_volley/punkduck_tennis_forehand_volley.bvh` |
| `tennis_backhand_2h` | `poses/punkduck_tennis_two-handed_backhand/punkduck_tennis_two-handed_backhand.bvh` |
| `tennis_serve_windup` | `poses/punkduck_tennis_serve_wind-up/punkduck_tennis_serve_wind-up.bvh` |

用 Blender 4.5.3 LTS 读取原包的单帧 BVH，目标是随仓库分发的 `rider0` MakeHuman MPFB
`game_engine` 骨架。脚本将旧骨架的全局旋转差转换为 Godot 身体坐标，应用到目标骨架的静止旋转，
导出 `RSHumanRig.DRIVEN` 的 20 根骨骼的全局四元数 `[x, y, z, w]`。数据仅包含旋转。

```sh
blender --background --factory-startup --python-exit-code 1 \
  --python tools/blender/convert_poses.py -- \
  --poses-zip path/to/poses02_cc0.zip --target game/assets/characters/rider0.glb \
  --output game/assets/shared/characters/poses/poses.json
```
