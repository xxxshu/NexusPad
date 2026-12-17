Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class WinEnum2 {
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr hWnd, EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr hWnd, uint msg, IntPtr wp, StringBuilder lp);
    delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    const uint WM_GETTEXT = 0x000D;
    public static List<string> DumpAll() {
        var results = new List<string>();
        EnumWindows((h, l) => {
            uint pid; GetWindowThreadProcessId(h, out pid);
            var sb = new StringBuilder(1024);
            SendMessage(h, WM_GETTEXT, (IntPtr)1024, sb);
            var top = sb.ToString();
            bool visible = IsWindowVisible(h);
            if (visible || top.Length > 0) {
                results.Add("TOP pid=" + pid + " vis=" + visible + " [" + top + "]");
            }
            EnumChildWindows(h, (c, l2) => {
                var cs = new StringBuilder(4096);
                SendMessage(c, WM_GETTEXT, (IntPtr)4096, cs);
                var text = cs.ToString();
                if (text.Length > 0) results.Add("  CHILD pid=" + pid + " [" + text + "]");
                return true;
            }, IntPtr.Zero);
            return true;
        }, IntPtr.Zero);
        return results;
    }
}
"@

$log = 'C:\Temp\np-dialog-text2.txt'
"=== dialog dump2 $(Get-Date) ===" | Out-File $log
$exe = 'E:\Code\NexusPad\src-tauri\target\debug\deps\lifecycle_reset-c49af3138f1e3927.exe'
$p = Start-Process -FilePath $exe -ArgumentList '--list' -PassThru
Start-Sleep -Seconds 4
[WinEnum2]::DumpAll() | ForEach-Object { $_ | Out-File $log -Append }
if (-not $p.HasExited) { $p.Kill() }
"=== done ===" | Out-File $log -Append
