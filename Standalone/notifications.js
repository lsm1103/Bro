import { execFile } from "node:child_process";
// 通知进程只显示固定文案。用户点击后才在后台生成短期管理链接。
export function notifyReview(open) {
  const title = "布洛有一条待确认的咨询",
    body = "点击查看问题，选择资料或回复。";
  const run = (file, args) =>
    execFile(
      file,
      args,
      { windowsHide: true, timeout: 150000 },
      (err, text) => {
        if (!err && text.trim() === "open") open().catch(() => {});
      },
    );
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
