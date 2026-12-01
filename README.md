# 润记 iOS / iPadOS

简洁顺手的本地笔记应用，与 Windows、macOS、Android 端数据互通。

## 功能

- **四大笔记类型**：图文笔记、涂鸦画板、思维导图、网络拓扑
- **多端同步**：扫码或输入配对码，与桌面端及安卓端同步笔记与图片
- **文字识别**：拍照或选择图片提取文字并建立搜索索引
- **备份与恢复**：通过系统「文件」应用导入或导出 `.rnbak` 备份包

## 安装方式

1. 前往 [Releases](../../releases) 下载最新 `RunNote-iOS-v*.ipa`。
2. 通过 **Sideloadly**、**SideStore** 或 **AltStore** 导入 `.ipa` 签名安装至 iPhone / iPad（iOS 16.0 及以上）。

## 本地开发构建（macOS）

```bash
python3 scripts/unpack_web_canvas.py
python3 scripts/generate_ios_icons.py
xcodegen generate
open RunNote.xcodeproj
```
