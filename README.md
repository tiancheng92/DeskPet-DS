# 蓝色大肥鱼（DeskPet）

运行在 macOS 14+ 上的纯原生桌面宠物应用（AppKit + SpriteKit + SwiftUI），支持物理抛接、多屏漫游、任意窗口趴窗、全屏避让、投喂托盘与亲密度成长、DeepSeek 流式聊天与截屏速问、本地长期记忆、远程 MCP / 本地 Skills 扩展、编程 / AI Agent 伴侣模式、专注番茄钟、电量与天气联动、B 站画中画陪看、日历/待办读取与确认写入、工作日打卡提醒和 5 款纯原生 Swift 内置小游戏。

## 环境要求

- macOS 14.0+（Swift 6.0+ 工具链，零 Node.js / WebKit 依赖）

## 构建与运行

```sh
make build        # 构建正式 Release 应用至 build/蓝色大肥鱼.app（不含任何测试代码）
make run          # 构建并启动应用
make unit-test    # 运行 SwiftPM 单元测试
make test         # 运行完整测试套件（签名测试 + Swift 单元测试 + App 端到端自测）
```

### 签名说明

`Scripts/select-signing-identity.sh` 会自动选择名为 `Blue Whale DeskPet Local Signing` 的专用自签名证书或本机 `Apple Development` 证书；也可通过 `make SIGNING_IDENTITY=<证书指纹> build` 手动指定一次，后续构建将记住该选择。未找到证书时退回临时签名（`-`）。

## 目录结构

- `Sources/DeskPetCore/`：核心库（状态机、物理与多屏、视频帧解码、DeepSeek 流式/工具/MCP、SQLite 存储、进程内 Chrome AppleScript 桥接、纯原生 Swift 小游戏与扩展设置）
- `Sources/DeskPet/`：正式版应用入口（零测试代码）
- `Sources/DeskPetSelfTest/`：仅 `make test` 编译的 `.app` 端到端集成自测入口
- `Tests/DeskPetTests/`：SwiftPM Swift Testing 单元测试（含 5 款小游戏规则与 JavaScriptCore 校验的 B 站页内脚本）
- `Tests/Signing.sh`：代码签名脚本测试
- `Resources/`：字体与应用图标
- `Art/`：115 段透明背景动画素材、`catalog.json` 与署名说明

## 本地数据

聊天记录、设置、API 密钥、长期记忆和视频总结缓存在本机 SQLite 数据库（权限 `0600`）：

```text
~/Library/Application Support/DeskPet/Chat.sqlite3
```

## 常用交互

- **单击 / 连续猛戳**：单击触发互动回应；短时间内连点 4–5 次触发委屈/甩尾巴炸毛吐槽
- **双击**：打开/收起聊天框（小游戏进行中为求提示/跳跃/暂停）
- **双指轻抚**：触发害羞与爱心特效（Lv.2 起触发双倍爱心）
- **拖拽甩出 / 趴窗**：物理甩抛、弹射与空中接住；抛到任意普通应用窗口边缘或菜单点「趴在当前窗口上」可趴在窗口边缘
- **拖放文件/图片到桌宠**：拖入时桌宠亮起「期待开饭」，松手自动打开聊天框并附带该文件/图片
- **投喂与亲密度**：右键/菜单栏「投喂大肥鱼」会在右下角弹出托盘（白饭、糖葫芦、冰淇淋、Token），拖到桌宠身上播放专属进食动画并 +1 亲密度，逐步解锁 Lv.1–Lv.5 专属舞蹈、神兽特效与更亲密的聊天语气
- **小游戏**：内置 5 款纯原生 Swift 小游戏（米饭海岸、井字棋、贪吃鲸、黑白棋、五子棋），胜负联动桌宠庆祝/气急败坏动画
- **专注番茄钟**：右键或菜单栏开启 25 / 45 分钟或自定义专注，专注期间安静陪伴、免打扰气泡，结束放礼花庆祝
- **编程 / AI Agent 伴侣与本地 Hook**：在「桌宠设置 → 快捷键与伴侣」中逐个添加要陪伴的 `.app`（自动按 Bundle ID 去重）；开启后哪个已勾选应用在最前台，大肥鱼就会自动蹦哒到该窗口顶部陪伴，窗口最大化或顶部空间不足时自动待在右下角，关闭开关即刻离窗；也可通过 `open "deskpet://notify?event=success&text=构建完成"` 或 `DistributedNotificationCenter`（`lab.deskpet.whale.notify`）让外部 Agent 主动通知桌宠
- **全局快捷键与截屏速问**：默认禁用，可在「桌宠设置 → 快捷键与伴侣」自行录制唤起聊天 / 截屏速问按键；聊天框左侧也有截屏按钮
- **聊天功能与命令**：支持搜索记录、导出 Markdown、清空记录、确认创建日历日程/提醒事项，以及 `/记住 <内容>`、`/忘掉 <关键词>`、`/记忆`（亦可在「桌宠设置 → 长期记忆」管理）
- **系统与环境联动**：低电量/充电反馈、可选天气感知、生日彩蛋与开机自启动（可在「桌宠设置 → 常规与陪伴」配置）
- **刷 B 站（纯原生 Swift）**：参考 [c1overzz/dsh-bili-scroll](https://github.com/c1overzz/dsh-bili-scroll)（MIT）实现，零 Python/Node.js 依赖。支持在聊天框直接口述或点击快捷按钮刷站并带封面图返回、原生扫码登录、多时间点每日定时、跨本地/Chrome/账号观看历史永久去重、原生「刷过的视频墙」，以及可选开启的 B 站私信双向对话和带反套话闸门的评论区 `@` 互动
