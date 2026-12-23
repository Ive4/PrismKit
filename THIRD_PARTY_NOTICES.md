# 第三方代码登记

| 项目 | 地址 | 许可证 | 借用了哪些文件或代码段 | 放在本仓库的位置 |
|---|---|---|---|---|
| Stats | https://github.com/exelban/stats | MIT | 改写 SMC 数据结构、读写协议与 CPU/GPU 温度传感器键表；参考风扇实测转速编码及 Apple Silicon `Ftst`/`F*Md`/`F*Tg` 调速序列、GPU 统计属性名和内存计算口径。未引入常驻提权后台或远程服务。 | `Sources/PrismKit/Performance/ChipTemperature.swift`、`FanControl.swift`、`SystemMetrics.swift` |
| sherpa-onnx（可选外部下载） | https://github.com/k2-fsa/sherpa-onnx | Apache-2.0 | 不随本仓库分发源码或二进制；仅在用户主动确认后按需下载官方固定版本（`v2.0.4`）`shared-no-tts` 动态运行时，或只读复用本机已安装的兼容动态库。`Sources/CSherpaOnnxABI/include/sherpa_onnx_abi.h` 为按公开 C API 结构布局编写的 MIT 声明头文件。 | 外部运行时目录 `~/Library/Application Support/PrismKit/Voice/Runtime/` |
| ONNX Runtime（可选外部下载） | https://github.com/microsoft/onnxruntime | MIT | 不随本仓库分发源码或二进制；随官方 `sherpa-onnx` macOS 运行时包在用户确认后按需下载并由隔离子进程 `--voice-worker` 加载。 | 外部运行时目录 `~/Library/Application Support/PrismKit/Voice/Runtime/` |
| Silero VAD（可选外部下载/只读复用） | https://github.com/snakers4/silero-vad | MIT | 不随本仓库分发权重文件；用于长音频静音切段，优先只读复用本机已有 `silero_vad_v5.onnx`。 | 外部运行时目录 |

## Stats

MIT License

Copyright (c) 2019 Serhiy Mytrovtsiy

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
