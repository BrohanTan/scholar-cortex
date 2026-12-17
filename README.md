# Scholar Cortex

一个面向 macOS 的 Zotero 论文导入、整理和阅读工具。可把 PDF 导入 Zotero 分类，在 `AI_paper` 中建立论文目录并关联 Zotero 附件；支持原文与译文并排预览、论文笔记，以及通过 Chrome 将 PDF 和可编辑指令交给 ChatGPT 或 Gemini。

## 功能

- 拖放或批量选择 PDF，并导入 Zotero「我的文库」中的分类。
- 复用已存在的 Zotero 附件，补齐本地软链接等未完成步骤。
- 在 `AI_paper` 中按论文整理原文、译文和独立笔记。
- 原文/译文左右并排预览，按 Zotero 分类和添加时间浏览论文。
- 通过 Chrome 扩展将 PDF 和指令交给 ChatGPT 或 Gemini；分析 prompt 可编辑和添加。
- Zotero 凭据和本地配置保存在 `.state`，不需要写入源码或提交到 Git。

## 运行要求

- macOS 13 或更新版本
- Xcode Command Line Tools（提供 `swiftc`）
- Zotero 桌面版，并开启本机应用通信
- Google Chrome，以及已登录的 ChatGPT 和/或 Gemini 账号

## 安装与构建

应用需要位于 Zotero 数据目录下的 `PaperDrop` 文件夹中，因为它会从应用位置定位 Zotero 的 `storage`、`AI_paper` 和 `zotero.sqlite`。不要把应用放到其他位置后直接运行。

1. 找到 Zotero 数据目录。在 Zotero 中打开「设置 → 高级」，查看数据目录位置。
2. 将本仓库克隆或解压到该目录下的 `PaperDrop` 文件夹。例如：

   ```text
   <Zotero 数据目录>/
   ├── zotero.sqlite
   ├── storage/
   ├── AI_paper/
   └── PaperDrop/
       ├── build.sh
       └── …
   ```

3. 在 Zotero「设置 → 高级」中开启允许此电脑上的其他应用与 Zotero 通信。
4. 在 `PaperDrop` 目录运行：

   ```bash
   ./build.sh
   open "Scholar Cortex.app"
   ```

构建不需要第三方包管理器或外部依赖。应用使用本机临时签名；首次打开时，如果 macOS 阻止启动，可在 Finder 中按住 Control 点按应用并选择「打开」。

### 让 Codex 自动安装

把下面这段指令发给 Codex。Codex 应先确认 Zotero 数据目录，再安装和构建；如果目标目录已有其他内容或未提交改动，应停下来说明情况，不要覆盖：

```text
请在这台 Mac 上安装 Scholar Cortex。

仓库：https://github.com/BrohanTan/scholar-cortex
安装位置：当前 Zotero 数据目录下的 PaperDrop 文件夹。

请按以下步骤操作：
1. 先从 Zotero「设置 → 高级」确认实际数据目录，不要猜测或使用示例路径。
2. 检查 <Zotero 数据目录>/PaperDrop：
   - 如果目录不存在，将上面的仓库克隆到该位置。
   - 如果它已经是 scholar-cortex 仓库，先检查 Git 工作区；仅在没有本地未提交改动时快进拉取 main。
   - 如果目录存在但不是这个仓库，或含有未提交改动，先停止并报告，不要覆盖、删除或移动其中内容。
3. 在 PaperDrop 目录运行 ./build.sh，确认生成 Scholar Cortex.app，并从该位置打开应用。
4. 不要读取、上传、删除或改动 .state、AI_paper、storage、zotero.sqlite 或其中的论文、笔记和凭据。
5. Chrome 扩展位于 PaperDrop/ChromeExtension。若无法代我在 Chrome 中加载扩展，请告诉我在 chrome://extensions 开启开发者模式并加载该目录。

完成后报告安装路径和构建结果。不要把用户数据或凭据提交到 GitHub。
```

## 同步代码

配置 GitHub 远端后，在该目录执行 `git pull --ff-only origin main` 拉取更新，再运行 `./build.sh` 编译本机应用。也可以运行 `./sync.sh` 一步完成拉取和构建。提交并推送改动使用标准 Git 命令：

```bash
git add <改动的文件>
git commit -m "描述改动"
git push origin main
```

Git 忽略本机应用、`.state/`、构建输出和 `dist/` 发布包，因此同步源码不会提交 Zotero 授权凭据、个人配置或论文文件。`Scholar Cortex.app` 位于忽略目录；拉取后需构建以更新它。

## Chrome 扩展

1. 在 Chrome 地址栏打开 `chrome://extensions`，开启「开发者模式」。
2. 点「加载已解压的扩展程序」，选择 `PaperDrop/ChromeExtension`。
3. 在 Chrome 登录 ChatGPT 或 Gemini。
4. 从 Scholar Cortex 发起翻译或分析，扩展会在对应聊天页面尝试准备附件和指令；请在页面确认附件后再发送。

扩展仅匹配 `chatgpt.com` 和 `gemini.google.com` 页面，并通过本机回环地址接收当前任务文件。它不读取账号密码或验证码。不同网站的界面变化可能影响附件自动确认；如果附件未出现，请在聊天页面手动添加 PDF。

## 数据与隐私

- `.state/` 含 Zotero 授权信息、prompt、下载任务和本地状态，已加入 `.gitignore`。不要提交该目录。
- PDF 和译文由用户选择存放在 Zotero 数据目录及 `AI_paper` 中，不包含在源码包或 GitHub 仓库。
- 向 ChatGPT 或 Gemini 发送论文会将文件交给相应服务处理，请仅发送你有权上传的文件。

## 开源协议

本项目以 MIT License 发布，第三方材料说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
