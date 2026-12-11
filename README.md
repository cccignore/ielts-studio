# IELTS Studio

自用的 macOS 雅思备考 app（SwiftUI，macOS 26 Liquid Glass），题库来自九分学长（个人使用授权）。

- `app/`：SwiftPM 工程，源码在 `app/Sources/IELTSStudio/`
- `sync/ieltsync.py`：题库同步脚本（目录、题目、答案），由 launchd 每天定时运行
- `scripts/`：打包安装 app、安装同步任务、生成图标
- `雅思题库同步与学习方案.md`：同步策略、拉取频率和各项功能说明

## 构建与安装

```bash
cd app && zsh ../scripts/build_app.sh   # 编译并安装到 ~/Applications/IELTS Studio.app
zsh scripts/install_sync.sh             # 安装每日同步任务（06:30，18:30 补答案）
```

同步使用九分学长客户端的登录状态，不在仓库或本地另存 token。
