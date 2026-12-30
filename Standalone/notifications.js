import { execFile } from "node:child_process";
// 随机标识让宿主在同一页面再次收到点击时也刷新。问题、提问者和授权上下文只留在本机。
export const codexWorkspace = "codex://mcp-app/bro@bro-local/bro_workspace";
export function reviewTarget(service, host, id, localPage) {
  const managed = service.s.managed;
  if (
    !service.waiting.has(id) &&
    !service.s.logs?.some((a) => a.id === id && a.unread)
  )
    return;
  if (managed.codex && (host === "codex" || !managed[host])) {
    service.reviewFocus = { id, nonce: crypto.randomUUID() };
    return codexWorkspace + "?review=" + service.reviewFocus.nonce;
  }
  const selected = managed[host]
    ? host
    : Object.keys(managed).find((h) => managed[h]);
  if (selected) return localPage({ host: selected, focus: id }, "workspace");
}
export function focusReview(service, host, result) {
  const focus = service.reviewFocus;
  if (host === "codex" && focus && result?.managed && result.audit) {
    if (
      service.waiting.has(focus.id) ||
      service.s.logs?.some((a) => a.id === focus.id && a.unread)
    ) {
      result.focus = focus.id;
      result.focusNonce = focus.nonce;
    } else delete service.reviewFocus;
  }
  return result;
}

export function notifyReview(open, kind = "review") {
  const title =
      kind === "reply"
        ? "布洛收到新回复"
        : kind === "document"
          ? "布洛收到文档投递"
          : kind === "incoming"
            ? "布洛收到新问题"
            : "布洛有一条待确认的咨询",
    body =
      kind === "review"
        ? "点击查看问题，选择资料或回复。"
        : "打开布洛查看消息。";
  const run = (file, args) =>
    execFile(
      file,
      args,
      { windowsHide: true, timeout: 150000 },
      (err, text) => {
        if (!err && text.trim() === "open") open().catch(() => {});
      },
    );
  // 普通消息用非阻塞通知，内容固定，不在锁屏上显示姓名或问题。
  if (process.platform === "darwin" && kind !== "review")
    return run("/usr/bin/osascript", [
      "-e",
      'display notification "' + body + '" with title "' + title + '"',
    ]);
  if (process.platform === "darwin")
    return run("/usr/bin/osascript", [
      "-e",
      'display dialog "布洛有一条待确认的咨询" buttons {"稍后", "查看"} default button "查看" giving up after 140',
      "-e",
      'if button returned of result is "查看" then return "open"',
    ]);
  if (process.platform !== "win32")
    return run("notify-send", [
      "--wait",
      "--action=open=查看",
      "--expire-time=140000",
      title,
      body,
    ]);
  const ps = `
 [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType=WindowsRuntime] > $null
 [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType=WindowsRuntime] > $null
 $xml=New-Object Windows.Data.Xml.Dom.XmlDocument
 $xml.LoadXml('<toast><visual><binding template="ToastGeneric"><text>${title}</text><text>${body}</text></binding></visual></toast>')
 $toast=[Windows.UI.Notifications.ToastNotification]::new($xml)
 Register-ObjectEvent -InputObject $toast -EventName Activated -SourceIdentifier Click > $null
 [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('Microsoft.Windows.PowerShell').Show($toast)
 if(Wait-Event -SourceIdentifier Click -Timeout 140){Write-Output 'open'}`;
  return run("powershell.exe", [
    "-NoProfile",
    "-NonInteractive",
    "-EncodedCommand",
    Buffer.from(ps, "utf16le").toString("base64"),
  ]);
}
