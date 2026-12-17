# 第三方代码登记

| 项目 | 地址 | 许可证 | 借用了哪些文件或代码段 | 放在本仓库的位置 |
|---|---|---|---|---|
| Stats | https://github.com/exelban/stats | MIT | 改写 SMC 数据结构、读写协议与 CPU/GPU 温度传感器键表；参考风扇实测转速编码及 Apple Silicon `Ftst`/`F*Md`/`F*Tg` 调速序列、GPU 统计属性名和内存计算口径。未引入常驻提权后台或远程服务。 | `Sources/PrismKit/Performance/ChipTemperature.swift`、`FanControl.swift`、`SystemMetrics.swift` |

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
