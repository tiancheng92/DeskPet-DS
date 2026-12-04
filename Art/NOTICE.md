# 角色与动作素材署名

角色原型「溟月」由[上善无形](https://space.bilibili.com/4456176)创作，DeepSeek 女仆鲸鱼娘造型由 [ZipZipPipe](https://space.bilibili.com/4168597) 设计。

本版本收录 [PC2005-cloud/dsh-pet 的完整 WebM 目录](https://github.com/PC2005-cloud/dsh-pet/tree/cd6e10dc818bf162c3e5c9907355fe1fdc3e82c1/dsh-pet/assets/webm)，共 115 段。115 段均来自[上游 macOS 透明 HEVC MOV 发布包](https://github.com/PC2005-cloud/dsh-pet/releases/tag/assets-mov)（2026-12-04 重新发布的归档 SHA-256 为 `20859f8b45408df6c202f21903a27276a238c7f8352619ee4dddc3a435b47948`，与先前归档 `3e6be25298d0abbcc6e38e910d2d1726a4787c1f6c189c60cd17fa88abb4e21d` 的原画一致，并新增「碰撞回应-眩晕扶额」）。随包的 60 帧/秒版本由 `Scripts/rebuild-movies.swift` 调用 `Scripts/interpolate-mov.swift` 从这些 24 帧/秒原画生成。

应用随包播放 640 × 360、60 帧/秒的透明 MOV（由上游 24 帧/秒素材经 `Scripts/interpolate-mov.swift` 本地插帧并重新编码）。动作目录保存各片段的帧数、显示比例和脚底位置；睡眠的开始、循环和起身共用相同的定位。衍生素材沿用 [CC BY-NC-SA 4.0](https://creativecommons.org/licenses/by-nc-sa/4.0/deed.zh-hans)，仅限非商业用途。公开展示或分发须保留署名和[上游项目链接](https://github.com/PC2005-cloud/dsh-pet)。

「蓝色大肥鱼」应用图标由 ImageGen 参照上述角色素材绘制，沿用相同的 CC BY-NC-SA 4.0 署名与许可。

图标生成提示词：参考图中的蓝发鲸鱼娘，画成 macOS 应用图标：近景大头像，保留鲸鳍耳、白色女仆发带和翘发，神情俏皮。清晰简洁的蓝色赛璐璐色块，浅青色圆角方形底板，板外透明，正方形构图，无字。

菜单栏鲸鱼标志取自 [DeepSeek 官方文档](https://api-docs.deepseek.com/img/logo-mark-light.svg)，由系统按菜单栏外观着色。

应用内字体「上首软糖体」（PostScript 名 SSRuanTangTi）沿用[上游字体文件](https://github.com/PC2005-cloud/dsh-pet/blob/cd6e10dc818bf162c3e5c9907355fe1fdc3e82c1/dsh-pet/assets/fonts/上首软糖体.ttf)。该字体标注「上首品牌策划有限公司 版权所有」，授权信息见[上首字库](https://www.ssfonts.com/)。

「刷 B 站」功能设计、证据评级规则、反套话闸门与 B 站私信/扫码流程参考自开源项目 [c1overzz/dsh-bili-scroll](https://github.com/c1overzz/dsh-bili-scroll)（MIT License），在本项目中以纯原生 Swift 重新实现。

MIT License

Copyright (c) 2026 PC2005-cloud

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
