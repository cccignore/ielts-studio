# IELTS Studio

一个 macOS 上的雅思备考 app（SwiftUI，macOS 26 Liquid Glass 界面）。题目和答案来自九分学长题库，在 app 里登录你自己的账号后同步到本机，在本机做题、复盘和复习。

主要功能：

- 今日页：考试倒计时、每日听力阅读计划、热榜和新题
- 听力、阅读题库：按专辑、Part、状态筛选，按雅思机考界面作答，交卷后逐题复盘，听力原文随录音逐句高亮
- 「问 Claude」侧栏：讲错题、同义替换、值得积累的表达，回答可以存为题目笔记，或一键把生词收进单词本
- 写作：机考写作页，交卷后由 Claude 按四项评分标准打分，给出逐句修改和改写范文
- 整套模考：听力、阅读按官方换算表出 Band 分，带分数走势；写作两篇批改后合成写作分
- 错题本（间隔复习）、单词本（离线词典、拼写复习）、逐句听写、统计
- 学习记录每天自动备份到 iCloud Drive

本仓库只有代码，不含任何题目内容。

## 需要准备

1. **macOS 26 或更新版本**，以及 **Xcode 26**（或对应的 Command Line Tools，需要 Swift 6.2）。同步引擎用系统自带的 `/usr/bin/python3`，装好 Command Line Tools 就有。
2. **一个邮箱。** 在 app 里用邮箱验证码登录题库账号，没有账号会自动注册；已有账号也可以用密码登录。不需要安装题库的桌面客户端。
3. **Claude Code CLI**（可选）。「问 Claude」和写作批改调用本机的 `claude` 命令，用的是你自己的 Claude 账号和额度。不装也能用其他功能。
4. **牛津英汉汉英词典**（可选）。单词本的释义来自 macOS 自带的「词典」app，在「词典 → 设置」里勾选「牛津英汉汉英词典」。

## 安装

```bash
git clone https://github.com/cccignore/ielts-studio.git
cd ielts-studio
zsh scripts/build_app.sh --open    # 编译、打包，安装到 ~/Applications/IELTS Studio.app 并打开
```

打开 app 后进入侧边栏的「题库同步」页，点「登录」，输入邮箱、收验证码登录。第一次登录后 app 会自动开始同步。

同步引擎随 app 打包。app 启动时把它装到 `~/Library/Application Support/IELTSStudio/sync/`，并装好每天 06:30 和 18:30 的定时同步，macOS 可能会提示 app 添加了后台项目。不想定时同步的话，在「题库同步」页关掉「每天自动同步」。

第一次同步会拉题库目录和全部题目（约 1000 个单元，单线程，请求间隔 2.5 秒，大约 1 小时），然后开始取答案。答案的取法是对每个单元交一次空白答卷再读批改结果，所以你的账号里会出现对应的交卷记录。为了不给服务器添压力，默认每天最多取 100 个单元的答案，每次交卷间隔 5 到 10 秒，全部取完大约需要一周。之后每天 06:30 自动同步一次，只处理新题和改动过的题；18:30 补上当天没取完的答案。

## 登录和权限

题库目录和题目内容不登录也能同步；答案和写作题需要登录。登录凭证保存在登录钥匙串里（条目名「IELTS Studio 题库登录」），app 不保存密码。同步引擎每 12 小时续期一次登录；登录失效时「题库同步」页会提示重新登录，这期间题目照常同步，答案等重新登录后再补。

如果账号没有开通某项功能，同步时会跳过这部分内容，「题库同步」页会写明缺的是哪一项权限，其余题目不受影响。

本机装过题库的桌面客户端并已登录的话，app 里没有登录时同步引擎会沿用客户端的登录状态。

同步进度可以在 app 侧边栏底部和「题库同步」页看到，也可以在终端查看（`zsh scripts/install_sync.sh --now` 可以不开 app 手动装定时任务并立即同步一次）：

```bash
python3 ~/Library/Application\ Support/IELTSStudio/sync/ieltsync.py status
tail -f ~/Library/Application\ Support/IELTSStudio/logs/sync.log
```

## 设置

在 app 里按 ⌘, 打开设置，可以调整：

- 机考：听力严格模式、全屏、字号和配色
- Claude：CLI 命令（默认在 PATH 里找 `claude`，也可以填完整路径）、模型和思考强度

## 数据放在哪里

- 题库和学习记录：`~/Library/Application Support/IELTSStudio/`（`bank.db` 是题库，`study.db` 是你的作答、错题和单词本）
- 每日备份：`~/Library/Mobile Documents/com~apple~CloudDocs/IELTS Studio 备份/`，保留最近 14 份

## 卸载

```bash
launchctl bootout gui/$(id -u)/local.ieltsstudio.sync
rm ~/Library/LaunchAgents/local.ieltsstudio.sync.plist
security delete-generic-password -s local.ieltsstudio.9fnnn   # 删除钥匙串里的登录凭证
rm -rf ~/Applications/IELTS\ Studio.app
rm -rf ~/Library/Application\ Support/IELTSStudio   # 会删除题库和学习记录，先确认备份
```

## 说明

题目、答案、解析和音频的版权属于九分学长。本项目只用于个人备考：请用自己的账号同步，遵守九分学长的服务条款，不要传播同步下来的内容，也不要调高同步频率。

同步策略和各功能的设计说明见 [雅思题库同步与学习方案.md](雅思题库同步与学习方案.md)。
