<div align="center">
  <img src="docs/assets/logo.svg" width="104" height="104" alt="Scholar Cortex logo">
  <h1>Scholar Cortex</h1>
  <h3>把论文读进 Zotero，把 AI 带进阅读。</h3>
  <p>为 macOS 打造的本地优先论文工作台。<br>从 PDF 导入、全文翻译到 AI 深度分析，一条工作流完成。</p>
  <p>
    <img src="https://img.shields.io/badge/macOS-13%2B-111827?style=flat-square" alt="macOS 13+">
    <img src="https://img.shields.io/badge/Swift-Native-F05138?style=flat-square&amp;logo=swift&amp;logoColor=white" alt="Native Swift">
    <img src="https://img.shields.io/badge/Zotero-Desktop-BB252A?style=flat-square" alt="Zotero Desktop">
    <img src="https://img.shields.io/github/license/BrohanTan/scholar-cortex?style=flat-square&amp;color=0F766E" alt="MIT License">
  </p>
  <p>
    <a href="#一键安装"><strong>一键安装 →</strong></a> &nbsp;·&nbsp;
    <a href="#overview">项目概览</a> &nbsp;·&nbsp;
    <a href="#核心功能">核心功能</a> &nbsp;·&nbsp;
    <a href="#手动安装">手动安装</a>
  </p>
</div>

## 一键安装

把下面整段提示词交给 Codex，让它完成安装。它会先确认你的 Zotero 数据目录，再检出仓库、构建并启动应用；如果目标位置已有其他内容或未提交改动，它会停下来报告。

```text
请在这台 Mac 上安装 Scholar Cortex：https://github.com/BrohanTan/scholar-cortex

1. 从 Zotero「设置 → 高级」确认实际数据目录，将仓库安装到该目录下的 PaperDrop 文件夹，不要猜测路径。
2. 若 PaperDrop 不存在，克隆仓库；若已是本仓库且工作区干净，仅快进更新 main；其他情况一律停止并报告，不要覆盖、删除或移动已有内容。
3. 在 PaperDrop 运行 ./build.sh，确认成功生成 Scholar Cortex.app 并打开它。
4. 除安装所需操作外，不要读取、上传或改动 .state、AI_paper、storage、zotero.sqlite、已有论文、笔记、凭据或 Chrome 账号资料。
5. Chrome 扩展位于 PaperDrop/ChromeExtension。若无法代我加载，请告诉我如何在 chrome://extensions 开启开发者模式并加载该目录。

完成后报告安装路径、构建结果，以及需要我手动完成的步骤。
```

## Overview

**从一篇 PDF，到一套留得下来的阅读工作流。**

Scholar Cortex 是一个面向 macOS 的本地优先论文工作台。它不替代 Zotero：Zotero 继续管理你的文献库，Scholar Cortex 把导入、归类、翻译、精读与分析串成一条顺畅的路径。论文进来后，原文、译文、笔记和分析指令都围绕这篇论文组织，而不是散落在下载文件夹与不同聊天窗口里。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/workflow-dark.svg">
    <img src="docs/assets/workflow-light.svg" alt="Scholar Cortex 工作流：导入与归类，同屏精读，交给 AI 深读">
  </picture>
</p>

| 少搬文件，多读论文 | 资料由你掌控 | AI 按你的问题工作 |
| :--- | :--- | :--- |
| 拖入 PDF，归入 Zotero 分类；论文目录、附件链接与译文归档自动衔接。 | Zotero 仍是文献中心；原文、译文和笔记保存在你的数据目录，不随源码分发。 | ChatGPT 或 Gemini 由你选择，指令可改、可加、可复用，是否发送由你确认。 |

## 核心功能

### 从一份 PDF 开始

把 PDF 拖进窗口，或一次选择多份。目标可以是已有 Zotero 分类，也可以新建。应用会复用已有附件，补齐 `AI_paper` 中缺失的论文目录与软链接，并清理已成功导入的源文件。原文件继续由 Zotero 管理，同时出现在你的阅读目录中。

### 原文、译文与笔记，同屏就位

左侧读原文，右侧读简体中文全文翻译。可以导入已有译文，也可以从应用发起全文翻译；下载的新译文会被自动识别、归档，并切换到阅读视图。笔记按论文独立保存、可随时展开，输入即自动保存。侧边栏按 Zotero 分类与添加时间整理，切换论文不用翻文件夹。

### 分析指令由你定义

内置全文翻译，以及实验结果解析、主方法与架构拆解、公式推导、伪代码实现、观点与结论提取、该领域解析、学术论文评审等分析指令。每条指令都能编辑，也可以添加自己的分析 prompt；不用每次重新解释你想怎么读这篇论文。

### 在 ChatGPT / Gemini 里继续深读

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

<p align="center"><sub>如果 Scholar Cortex 对你的阅读有帮助，欢迎 Star 支持这个项目。</sub></p>
