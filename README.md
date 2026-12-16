# IELTS Studio

一个 macOS 上的雅思备考 app（SwiftUI，macOS 26 Liquid Glass 界面）。题目和答案来自九分学长题库，在 app 里登录你自己的账号后同步到本机，在本机做题、复盘和复习。

主要功能：

- 今日页：考试倒计时、四科估分和目标分差距、每日听力阅读写作口语计划、热榜和新题
- 听力、阅读题库：按专辑、Part、状态筛选，按雅思机考界面作答，交卷后逐题复盘，听力原文随录音逐句高亮
- 「问 Claude」侧栏：讲错题、同义替换、值得积累的表达，回答可以存为题目笔记，或一键把生词收进单词本
- 写作：机考写作页，交卷后由 Claude 按四项评分标准打分，给出逐句修改和改写范文
- 口语：和 AI 考官实时语音对话（完整模考、单项 Part 1/2/3、陪练），可导入当季口语题库按题考，结束后听录音按四项评分标准打分，包括发音，并给出参考回答
- 整套模考：听力、阅读按官方换算表出 Band 分，带分数走势；写作两篇批改后合成写作分
- 错题本（间隔复习）、单词本（离线词典、拼写复习）、逐句听写、统计
- 学习记录每天自动备份到 iCloud Drive

本仓库只有代码，不含任何题目内容。

## 需要准备

1. **macOS 26 或更新版本**，以及 **Xcode 26**（或对应的 Command Line Tools，需要 Swift 6.2）。同步引擎用系统自带的 `/usr/bin/python3`，装好 Command Line Tools 就有。
2. **一个邮箱。** 在 app 里用邮箱验证码登录题库账号，没有账号会自动注册；已有账号也可以用密码登录。不需要安装题库的桌面客户端。
3. **Claude Code CLI**（可选）。「问 Claude」和写作批改调用本机的 `claude` 命令，用的是你自己的 Claude 账号和额度。不装也能用其他功能。
4. **Gemini API key**（可选，口语练习用）。见下文「口语」。
5. **牛津英汉汉英词典**（可选）。单词本的释义来自 macOS 自带的「词典」app，在「词典 → 设置」里勾选「牛津英汉汉英词典」。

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

## 口语

口语页用 Google 的 Gemini 实时语音模型当考官：你说话，它实时听、用语音回答。完整模考按 Part 1、2、3 的顺序进行，Part 2 有题卡、1 分钟准备和 2 分钟陈述计时，时间到了考官会打断你。结束后，app 把你的录音和对话记录交给 Gemini 批改，按流利与连贯、词汇、语法、发音四项给分，列出发音问题、可以说得更好的句子和值得积累的表达，表达可以一键收进单词本；还会把你的主要回答改成 7.5 分左右的参考回答，可以点「同样的题再练一次」照着再说，报告里会对比两次的分数。

口语页可以导入当季口语题库：PDF、Word、Markdown、文本、截图，或从网页复制的文字都行，也可以把文件直接拖到题库卡片上。导入时 Gemini 把它整理成 Part 1 话题和带 Part 3 问题的 Part 2 题卡，存在本机的学习库里，不会上传到别处。之后考官按题库出题，没练过的话题优先，题库窗口里能看到每个话题练过几次、最近得分，也能指定某个话题来练。雅思口语每年 1、5、9 月换题，新一季题库出来后再导入一份即可。

使用前需要一个 Gemini API key：

1. 在 [Google AI Studio](https://aistudio.google.com/) 生成 API key。订阅了 Google AI Pro 或 Ultra 的话，先在 Google 开发者计划里领取订阅附带的每月 Google Cloud 额度，关联到 AI Studio 的项目上，用量从额度里扣。
2. 在 app 的设置 › AI 口语 里粘贴 key，点「检查」。key 存在钥匙串里。

第一次开始对话时系统会请求麦克风权限。app 默认开启系统的回声消除，外放也能用；效果不好时戴上耳机。对话时你的声音会实时发给 Google；录音只存在本机的 `~/Library/Application Support/IELTSStudio/speaking/`，批改时上传一次。

## 设置

在 app 里按 ⌘, 打开设置，可以调整：

- 机考：听力严格模式、全屏、字号和配色
- Claude：CLI 命令（默认在 PATH 里找 `claude`，也可以填完整路径）、模型和思考强度
- AI 口语：Gemini API key、实时对话模型、批改模型和考官声音（模型留空时自动选择）

## 数据放在哪里

- 题库和学习记录：`~/Library/Application Support/IELTSStudio/`（`bank.db` 是题库，`study.db` 是你的作答、错题和单词本）
- 每日备份：`~/Library/Mobile Documents/com~apple~CloudDocs/IELTS Studio 备份/`，保留最近 14 份

## 卸载

```bash
launchctl bootout gui/$(id -u)/local.ieltsstudio.sync
rm ~/Library/LaunchAgents/local.ieltsstudio.sync.plist
security delete-generic-password -s local.ieltsstudio.9fnnn   # 删除钥匙串里的登录凭证
security delete-generic-password -s local.ieltsstudio.gemini   # 删除 Gemini API key
rm -rf ~/Applications/IELTS\ Studio.app
rm -rf ~/Library/Application\ Support/IELTSStudio   # 会删除题库和学习记录，先确认备份
```

## 说明

题目、答案、解析和音频的版权属于九分学长。本项目只用于个人备考：请用自己的账号同步，遵守九分学长的服务条款，不要传播同步下来的内容，也不要调高同步频率。

同步策略和各功能的设计说明见 [雅思题库同步与学习方案.md](雅思题库同步与学习方案.md)。
