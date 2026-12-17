chrome.runtime.onMessage.addListener((message, sender, reply) => {
    if (message?.type !== "paperdrop" || sender.frameId !== 0 ||
        !sender.url || !["https://chatgpt.com", "https://gemini.google.com"].includes(new URL(sender.url).origin)) return;
    const { port, token, part } = message;
    if (!Number.isInteger(port) || port < 1024 || port > 65535 ||
        !/^[a-f0-9]{32}$/.test(token) ||
        !(part === "job" || Number.isInteger(part) && part >= 0 && part < 128)) return;
    (async () => {
        const response = await fetch(`http://127.0.0.1:${port}/${token}/${part}`, {
            headers: { "X-PaperDrop": token },
            cache: "no-store",
            credentials: "omit",
            redirect: "error"
        });
        if (!response.ok) throw new Error("Scholar Cortex 连接已结束。请从应用重新打开。");
        if (part === "job") return response.json();
        const bytes = new Uint8Array(await response.arrayBuffer());
        let binary = "";
        for (let offset = 0; offset < bytes.length; offset += 8192) {
            binary += String.fromCharCode(...bytes.subarray(offset, offset + 8192));
        }
        return btoa(binary);
    })().then(value => reply({ value }), () => reply({ error: "无法连接 Scholar Cortex。请回到应用重新打开。" }));
    return true;
});
