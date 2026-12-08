# 高尔夫音效来源

下表六个 WAV 为项目根据 #139 编写脚本生成的原创合成音效。脚本只使用数学振荡器、滤波、包络和固定种子伪随机噪声，未使用他人的录音、采样或其他外部素材。按项目根目录 MIT 许可证分发。

| 文件 | 用途 | 格式 | 许可 |
|---|---|---|---|
| `golf_hit.wav` | 全挥和切杆击球 | 0.30 秒，单声道 PCM | MIT |
| `golf_putt.wav` | 推杆击球 | 0.13 秒，单声道 PCM | MIT |
| `golf_cup.wav` | 进洞 | 0.49 秒，单声道 PCM | MIT |
| `golf_splash.wav` | 入水 | 0.64 秒，单声道 PCM | MIT |
| `links_amb.wav` | 海岸林克斯环境声 | 8 秒，单声道 PCM，无缝循环 | MIT |
| `park_amb.wav` | 夕阳庄园环境声 | 9 秒，单声道 PCM，无缝循环 | MIT |

再生成时执行 `python tools/build_golf_audio.py`。输出均为 44.1 kHz、16 bit。循环在脚本中用 125 ms 余弦交叉淡化闭合，在游戏中播放整个片段。各文件哈希由发布审计生成并写入 [素材清单](../../../docs/ASSET_MANIFEST.json)。
