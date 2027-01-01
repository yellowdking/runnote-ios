# 润记 iOS / iPadOS

简洁顺手的本地加密笔记应用，适配 iPhone 与 iPad 分栏布局，与 Windows、Android 端数据互通。

## 核心功能

- **五大笔记类型**：图文笔记、语音笔记、涂鸦画板、思维导图、网络拓扑，支持图片、文档/PDF、视频与语音附件。
- **主库锁屏与单篇密码锁**：支持应用密码锁屏、空闲自动锁屏与单篇笔记独立密码锁。
- **跨端加密同步与共享空间**：扫码或输入配对码完成双向设备配对，支持单次发送与共享空间自动同步（源笔记修改自动更新至空间成员、单拥有者治理与解绑自动清理）。
- **临时网页分享（双轨流式附件）**：生成临时只读网页链接，支持图片、文档/PDF、视频与语音附件（`≤ 15 MB` 端到端加密，`> 15 MB` 分片流式落盘，支持 `1 小时` / `24 小时` / `7 天` 有效期、`阅后即焚` 与一键撤销）。
- **文字识别与备份**：本地 OCR 识字建立搜索索引；支持通过系统「文件」应用导入或导出 `.rnbak` 加密备份包。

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
