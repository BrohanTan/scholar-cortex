<div align="center">
  <img src="docs/assets/hero-comic.svg" width="100%" alt="Scholar Cortex — 把论文读进 Zotero，把 AI 带进阅读。">
  <p>
    <img src="https://img.shields.io/badge/macOS-13%2B-FFD84D?style=for-the-badge&amp;labelColor=081421" alt="macOS 13+">
    <img src="https://img.shields.io/badge/Swift-Native-FF8174?style=for-the-badge&amp;labelColor=081421&amp;logo=swift&amp;logoColor=white" alt="Native Swift">
    <img src="https://img.shields.io/badge/Zotero-Desktop-34E0CD?style=for-the-badge&amp;labelColor=081421" alt="Zotero Desktop">
    <img src="https://img.shields.io/github/license/BrohanTan/scholar-cortex?style=for-the-badge&amp;labelColor=081421&amp;color=B49CFF" alt="MIT License">
  </p>
  <p>
    <a href="#一键安装"><strong>⚡ 一键安装</strong></a> &nbsp;·&nbsp;
    <a href="#真机演示"><strong>🎬 看实操</strong></a> &nbsp;·&nbsp;
    <a href="#overview"><strong>🧭 项目概览</strong></a> &nbsp;·&nbsp;
    <a href="#核心功能"><strong>🕹 核心功能</strong></a> &nbsp;·&nbsp;
    <a href="https://github.com/BrohanTan/scholar-cortex/stargazers"><strong>⭐ Star</strong></a>
  </p>
  <p>
    <a href="https://github.com/BrohanTan/scholar-cortex/stargazers"><img src="https://img.shields.io/github/stars/BrohanTan/scholar-cortex?style=flat-square&amp;label=STARS&amp;labelColor=081421&amp;color=FFD84D&amp;logo=github" alt="在 GitHub 给 Scholar Cortex 点 Star"></a>
  </p>
</div>

## 一键安装

> [!TIP]
> **整段复制，丢给 Codex。** 它会先确认 Zotero 数据目录，再检出仓库、构建并启动应用；如果目标位置已有其他内容或未提交改动，它会停下来报告，不会覆盖。

```text
请在这台 Mac 上安装 Scholar Cortex：https://github.com/BrohanTan/scholar-cortex

1. 从 Zotero「设置 → 高级」确认实际数据目录，将仓库安装到该目录下的 PaperDrop 文件夹，不要猜测路径。
2. 若 PaperDrop 不存在，克隆仓库；若已是本仓库且工作区干净，仅快进更新 main；其他情况一律停止并报告，不要覆盖、删除或移动已有内容。
3. 在 PaperDrop 运行 ./build.sh，确认成功生成 Scholar Cortex.app 并打开它。
4. 除安装所需操作外，不要读取、上传或改动 .state、AI_paper、storage、zotero.sqlite、已有论文、笔记、凭据或 Chrome 账号资料。
5. Chrome 扩展位于 PaperDrop/ChromeExtension。若无法代我加载，请告诉我如何在 chrome://extensions 开启开发者模式并加载该目录。

完成后报告安装路径、构建结果，以及需要我手动完成的步骤。
```

不想用 Codex？直接看下面的真机演示，或跳到[手动安装](#手动安装)。

## 真机演示

<p align="center">
  <a href="docs/assets/demo.gif"><img src="docs/assets/demo.gif" alt="Scholar Cortex 真实应用界面演示：点击预览，左右并排查看原文与译文，展开笔记并输入一句判断，内容自动保存。" width="100%"></a>
</p>
<p align="center"><sub><strong>14 秒真实操作</strong> · 点开「预览」→ 原文 × 译文 → 展开笔记 → 写下一句判断并自动保存<br>演示使用虚构论文与隔离数据，不展示或修改真实论文与账号 · 点击画面看原尺寸</sub></p>

**不是动效稿，是跑起来的 Scholar Cortex。** 左侧原文、右侧译文，笔记就贴在论文下方；输入的每个字都会落进本地的 `笔记.md`，下次打开还在。演示没有接入真实论文，画面中的《Attention Atlas》与笔记都是为展示而生成的样例。

[查看静态封面](docs/assets/demo-poster.png) · [打开 GIF 原图](docs/assets/demo.gif)

## Overview

**把 Zotero 当主机，把 Scholar Cortex 当你的「论文阅读外设」。**

Scholar Cortex 是一个面向 macOS 的本地优先论文工作台。它不替代 Zotero：Zotero 继续管理你的文献库，它把导入、归类、翻译、精读与分析串成一条顺畅的路径。论文进来之后，原文、译文、笔记和分析指令都围绕同一篇论文组织，不再散落在下载文件夹与多个聊天窗口里。

<p align="center">
  <a href="docs/assets/workflow-comic.svg"><img src="docs/assets/workflow-comic.svg" width="100%" alt="Scholar Cortex 三步工作流：导入与归类、同屏精读、交给 AI 深读。"></a>
</p>

| ⚡ 少搬文件，多读论文 | 🛡 资料由你掌控 | 🧠 AI 按你的问题工作 |
| :--- | :--- | :--- |
| 拖入 PDF，归入 Zotero 分类；论文目录、附件链接与译文归档自动衔接。 | Zotero 仍是文献中心；原文、译文和笔记保存在你的数据目录，不随源码分发。 | ChatGPT 或 Gemini 由你选择，指令可改、可加、可复用，是否发送由你确认。 |

## 核心功能

### 01 / 把 PDF 丢进来，让 Zotero 接住

拖放或批量选择 PDF，目标可以是已有 Zotero 分类，也可以现场新建。应用会复用已有附件，补齐 `AI_paper` 中缺失的论文目录与软链接；导入成功后，源文件移到废纸篓。原文件继续由 Zotero 管理，同时出现在你的阅读目录中。

### 02 / 原文 × 译文，左右并排

左侧读原文，右侧读简体中文全文翻译。可以导入已有译文，也可以从应用发起全文翻译；下载的新译文会被自动识别、归档，并切换到阅读视图。侧边栏按 Zotero 分类与添加时间整理，切换论文不用翻文件夹。

### 03 / 笔记贴着论文走，自动保存

每篇论文都有独立笔记，随时展开、收起，输入即自动保存。读到这里想到的问题，不必再开一个文档：「先写下自己的判断，再让 AI 来挑战它。」

### 04 / 分析指令，由你定义

内置全文翻译，以及实验结果解析、主方法与架构拆解、公式推导、伪代码实现、观点与结论提取、该领域解析、学术论文评审等分析指令。每条指令都能编辑，也可以添加自己的分析 prompt；不用每次重新解释你想怎么读这篇论文。

### 05 / 把 PDF 和指令，一起交给 ChatGPT / Gemini

加载 Chrome 扩展后，从应用发起翻译或选择一条分析指令：扩展会在已登录的聊天页面附上当前 PDF，并填入你的指令。发送前由你确认附件和内容，后续追问、比较与整理都可以留在原来的对话里。

## 手动安装

> [!IMPORTANT]
> 应用必须位于 `<Zotero 数据目录>/PaperDrop`。它会从应用位置定位同级的 `storage`、`AI_paper` 和 `zotero.sqlite`，请勿移到其他位置后直接运行。

**运行要求**：macOS 13 或更新版本 · Xcode Command Line Tools（提供 `swiftc`）· Zotero 桌面版 · Google Chrome。使用翻译和分析功能时，需要在 Chrome 中登录 ChatGPT 和/或 Gemini。

1. 在 Zotero「设置 → 高级」中确认数据目录的位置。
2. 将本仓库克隆或解压到该目录下的 `PaperDrop` 文件夹：

   ```text
   <Zotero 数据目录>/
   ├── zotero.sqlite
   ├── storage/
   ├── AI_paper/
   └── PaperDrop/
       ├── build.sh
       └── ChromeExtension/
   ```

3. 在同一设置页开启本机应用与 Zotero 的通信。
4. 在 `PaperDrop` 目录构建并打开应用：

   ```bash
   ./build.sh
   open "Scholar Cortex.app"
   ```

构建不需要额外的包管理器或 Swift 包依赖。应用使用本机临时签名；首次启动若被 macOS 拦截，请在 Finder 中按住 Control 点按应用，再选择「打开」。

## Chrome 扩展

1. 打开 `chrome://extensions`，开启「开发者模式」。
2. 点击「加载已解压的扩展程序」，选择 `PaperDrop/ChromeExtension` 文件夹。
3. 在 Chrome 中登录 ChatGPT 或 Gemini。
4. 回到 Scholar Cortex 发起翻译或分析，在聊天页面确认附件后再发送。

扩展仅匹配 `chatgpt.com` 和 `gemini.google.com`，通过本机回环地址接收当前任务文件。它不读取账号密码或验证码。聊天网站改版可能影响附件的自动填入；如果 PDF 没有出现，请在聊天页面手动添加。

## 数据与隐私

- `.state/` 保存 Zotero 授权信息、分析指令、下载任务和本地状态，已加入 `.gitignore`；不要提交或分享该目录。
- PDF、译文和笔记保存在你的 Zotero 数据目录中，不包含在源码或 GitHub 仓库里。
- 把论文交给 ChatGPT 或 Gemini，意味着文件将交由相应服务处理。请仅发送你有权上传的内容。

## 开源协议

本项目以 [MIT License](LICENSE) 发布。内置分析指令的第三方参考见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

---

<div align="center">
  <h3>⭐ 论文已经够难读了，好工具不该再难找</h3>
  <p>如果 Scholar Cortex 帮你少搬了一次 PDF、少切了一次窗口，<br>就给它一颗 Star——也让下一位科研人更快遇到它。</p>
  <a href="https://github.com/BrohanTan/scholar-cortex/stargazers">
    <img src="https://img.shields.io/badge/STAR%20THE%20REPO-FFD84D?style=for-the-badge&amp;labelColor=081421&amp;logo=github&amp;logoColor=white" alt="Star Scholar Cortex on GitHub" height="42">
  </a>
  <p><sub>发现问题？<a href="https://github.com/BrohanTan/scholar-cortex/issues">开个 Issue</a>，或者直接提 PR。</sub></p>
</div>
