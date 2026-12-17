function startPaperDrop() {
    const job = /^#paperdrop=(\d{4,5})\.([a-f0-9]{32})$/.exec(location.hash);
    const gemini = location.origin === "https://gemini.google.com";
    const home = gemini ? /^\/app\/?$/.test(location.pathname) : location.pathname === "/";
    if (!job || !home) return;
    try {
        history.replaceState(history.state, "", location.pathname + location.search);
    } catch {
        return;
    }

    const request = async part => {
        const response = await chrome.runtime.sendMessage({ type: "paperdrop", port: Number(job[1]), token: job[2], part });
        if (!response || response.error) throw new Error(response?.error ?? "Scholar Cortex 连接不可用。");
        return response.value;
    };

    let banner;
    function show(message) {
        if (!banner?.isConnected) {
            banner = document.createElement("div");
            banner.setAttribute("role", "status");
            Object.assign(banner.style, {
                position: "fixed", bottom: "16px", right: "16px", zIndex: 2147483647,
                background: "#202020", color: "white", padding: "10px 14px",
                borderRadius: "8px", maxWidth: "360px", font: "14px system-ui"
            });
            banner.addEventListener("click", () => banner.remove());
            document.documentElement.append(banner);
        }
        banner.textContent = message;
    }

    const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
    const findComposer = () => gemini
        ? document.querySelector('rich-textarea [contenteditable="true"], .ql-editor[contenteditable="true"]')
        : document.querySelector('#prompt-textarea, form [contenteditable="true"][role="textbox"], form textarea');

    async function attach() {
        let composer;
        for (let attempt = 0; attempt < 40; attempt++) {
            composer = findComposer();
            const login = document.querySelector('[data-testid="login-button"], a[href="/auth/login"]');
            if (composer && !(login && login.getClientRects().length)) break;
            composer = null;
            await new Promise(resolve => setTimeout(resolve, 250));
        }
        if (!composer) throw new Error("请在 Chrome 登录所选服务，然后从 Scholar Cortex 重新打开。");
        show("Scholar Cortex 正在准备 PDF 和论文指令…");
        const { filename, prompt, chunks } = await request("job");
        if (!Number.isInteger(chunks) || chunks < 1 || chunks > 128) throw new Error("PDF 大小无效。");
        const bytes = [];
        for (let index = 0; index < chunks; index++) {
            const encoded = await request(index);
            bytes.push(Uint8Array.from(atob(encoded), character => character.charCodeAt(0)));
        }
        composer = findComposer();
        if (!composer || (composer.value ?? composer.textContent).trim()) {
            throw new Error("聊天框不可用或已有内容。请从 Scholar Cortex 重新打开 ChatGPT。");
        }
        const file = new File(bytes, filename, { type: "application/pdf" });
        const transfer = new DataTransfer();
        transfer.items.add(file);
        const form = composer.closest("form");
        const inputs = Array.from(document.querySelectorAll('input[type="file"]')).filter(input =>
            !input.disabled && input.accept.toLowerCase().split(",").some(value =>
                ["", "*", "*/*", ".pdf", "application/pdf", "application/*"].includes(value.trim())));
        const input = inputs.find(candidate => form?.contains(candidate)) ?? (inputs.length === 1 ? inputs[0] : null);
        if (input?.files?.length) throw new Error("聊天框已有附件。请重新打开新的 ChatGPT 对话。");

        const geminiCards = [
            "uploader-file-preview", "file-preview",
            '[data-test-id="file-preview"]', '[data-testid="file-preview"]',
            '[data-test-id="uploaded-file"]', '[data-testid="uploaded-file"]'
        ].join(", ");
        const inputArea = current => current?.closest("input-container, .input-area-container, form");
        const visible = element => element.getClientRects().length > 0;
        const existingCards = new Set(Array.from(inputArea(composer)?.querySelectorAll(geminiCards) ?? []).filter(visible));
        if (gemini && existingCards.size) throw new Error("聊天框已有附件，请从 Scholar Cortex 打开新对话。");

        async function attachmentVisible(attempts) {
            for (let attempt = 0; attempt < attempts; attempt++) {
                const current = findComposer();
                const container = inputArea(current) ?? current?.closest("main") ?? document.body;
                const named = Array.from(container.querySelectorAll("[title], [aria-label], [data-tooltip], [mattooltip]"))
                    .some(element => visible(element) && ["title", "aria-label", "data-tooltip", "mattooltip"]
                        .some(attr => element.getAttribute(attr)?.includes(filename)));
                const card = gemini && Array.from(inputArea(current)?.querySelectorAll(geminiCards) ?? [])
                    .some(element => visible(element) && !existingCards.has(element));
                if (named || card || container.innerText?.includes(filename)) return true;
                await pause(250);
            }
            return false;
        }

        function dropFile(target) {
            for (const type of ["dragenter", "dragover", "drop"]) {
                target.dispatchEvent(new DragEvent(type, {
                    bubbles: true, cancelable: true, composed: true, dataTransfer: transfer
                }));
            }
        }

        if (input) {
            input.files = transfer.files;
            input.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
            input.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
        } else {
            dropFile(composer);
        }
        let attached = await attachmentVisible(32);
        if (!attached && gemini && input) {
            const current = findComposer();
            if (current) dropFile(current);
            attached = await attachmentVisible(32);
        }
        if (!attached) {
            findComposer()?.dispatchEvent(new ClipboardEvent("paste", {
                bubbles: true, cancelable: true, composed: true, clipboardData: transfer
            }));
            attached = await attachmentVisible(32);
        }
        if (!attached) {
            show("未能确认附件，指令尚未填入。如果已看到 PDF，直接复制指令；否则先手动添加原文。");
            const save = document.createElement("button");
            save.textContent = "保存原文 PDF";
            save.style.marginLeft = "8px";
            save.addEventListener("click", event => {
                event.stopPropagation();
                const url = URL.createObjectURL(file);
                const link = document.createElement("a");
                link.href = url;
                link.download = filename;
                link.click();
                setTimeout(() => URL.revokeObjectURL(url), 30000);
            });
            banner.append(save);
            const copy = document.createElement("button");
            copy.textContent = "复制指令";
            copy.addEventListener("click", async event => {
                event.stopPropagation();
                try {
                    await navigator.clipboard.writeText(prompt);
                    copy.textContent = "已复制";
                } catch {
                    const field = document.createElement("textarea");
                    field.value = prompt;
                    banner.append(field);
                    field.select();
                }
            });
            banner.append(copy);
            return;
        }

        composer = findComposer();
        if (!composer || (composer.value ?? composer.textContent).trim()) {
            throw new Error("附件已添加，但聊天框已有内容。");
        }
        composer.focus();
        if (!document.execCommand("insertText", false, prompt)) {
            if (composer instanceof HTMLTextAreaElement) {
                Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, "value").set.call(composer, prompt);
            } else {
                composer.textContent = prompt;
            }
            composer.dispatchEvent(new InputEvent("input", { bubbles: true, data: prompt, inputType: "insertText" }));
        }
        show("请确认 PDF 附件完整上传后再点发送。点击此提示可关闭。");
    }

    attach().catch(error => show(error.message));
}

startPaperDrop();
if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", startPaperDrop, { once: true });
}
window.addEventListener("hashchange", startPaperDrop);
