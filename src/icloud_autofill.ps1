param(
    [int]$Minutes = 0,
    [string]$LogFile = 'D:\Deepseek Harness\autofill.log'
)
# iCloud Passwords auto-fill helper (v3)
#
# READ  : the 6-digit code is read from Apple's helper dialog via UI Automation (element autoId=1001).
#         Apple blocks screen capture of that dialog (WDA_MONITOR) but its accessibility text is readable.
# WRITE : keystrokes are injected ONLY when ALL of these hold:
#           - a 6-digit code is currently displayed by iCloudPasswordsExtensionHelper
#           - keyboard focus is inside one of Apple's own PIN inputs (ClassName 'PIN', HTML class of the
#             extension popup) - i.e. the user has the extension popup open and focused
#           - the six PIN inputs are all verified empty (all six must be locatable)
#           - this code has been injected fewer than 3 times, with a cooldown between attempts
#         The window input layout is temporarily switched to en-US (so digits bypass the Chinese IME)
#         and switched back afterwards. Nothing else on the machine is modified.
#
# Minutes = 0 means run until stopped.

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Text;
using System.Runtime.InteropServices;
public class AfNative {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern IntPtr GetKeyboardLayout(uint idThread);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hWnd, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr p);
    delegate bool EnumProc(IntPtr h, IntPtr p);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    // cheap check (microseconds, no UI Automation): does this process currently own a visible window?
    public static bool HasVisibleWindow(uint targetPid) {
        bool found = false;
        EnumWindows(delegate(IntPtr h, IntPtr p) {
            uint pid; GetWindowThreadProcessId(h, out pid);
            if (pid == targetPid && IsWindowVisible(h)) { found = true; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }
    // returns "class|WxH" of the current foreground window, e.g. "Chrome_WidgetWin_1|480x402"
    public static string ForegroundInfo() {
        IntPtr h = GetForegroundWindow();
        var sb = new StringBuilder(256);
        GetClassName(h, sb, 256);
        RECT r; GetWindowRect(h, out r);
        return sb.ToString() + "|" + (r.R - r.L) + "x" + (r.B - r.T);
    }
    [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] public struct HARDWAREINPUT { public uint uMsg; public ushort wParamL; public ushort wParamH; }
    [StructLayout(LayoutKind.Explicit)] public struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; [FieldOffset(0)] public HARDWAREINPUT hi; }
    [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public InputUnion U; }
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
    public static bool TypeDigits(string digits) {
        var list = new List<INPUT>();
        foreach (char c in digits) {
            if (c < '0' || c > '9') continue;
            INPUT down = new INPUT(); down.type = 1; down.U.ki.wVk = (ushort)(0x30 + (c - '0'));
            INPUT up = down; up.U.ki.dwFlags = 0x0002;
            list.Add(down); list.Add(up);
        }
        if (list.Count == 0) return false;
        var arr = list.ToArray();
        uint sent = SendInput((uint)arr.Length, arr, Marshal.SizeOf(typeof(INPUT)));
        return sent == (uint)arr.Length;
    }
}
"@

function Write-Log([string]$msg) {
    $line = ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $msg)
    Write-Output $line
    try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 } catch { }
}

# --- hard fail if the native helper did not compile (otherwise every system call silently fails) ---
if (-not ('AfNative' -as [type])) {
    Write-Log 'FATAL: the native helper class failed to compile - exiting (nothing can work without it)'
    exit 1
}

# --- single instance guard ---
$createdNew = $false
$script:mutex = New-Object System.Threading.Mutex($true, 'Local\iCloudPasswordsAutoFill', [ref]$createdNew)
if (-not $createdNew) { Write-Log 'ABORT: another instance is already running'; exit 0 }

# --- log rotation ---
try {
    if ((Test-Path $LogFile) -and ((Get-Item $LogFile).Length -gt 512KB)) { Move-Item $LogFile "$LogFile.old" -Force }
} catch { }

$root = [System.Windows.Automation.AutomationElement]::RootElement
$pinCond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ClassNameProperty, 'PIN')
$enUsHkl = 0x04090409

function Get-Value($el) {
    try { return $el.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).Current.Value } catch { return $null }
}

# returns the six PIN inputs if they can all be located, otherwise $null
function Get-AllPins() {
    try {
        $found = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $pinCond)
        if ($found.Count -eq 6) { return @($found) }
    } catch { }
    return $null
}

# fallback: walk up from the focused element to find six sibling PIN inputs
function Get-PinsFromFocus($focused) {
    try {
        $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
        $parent = $walker.GetParent($focused)
        if ($parent) {
            $kids = $parent.FindAll([System.Windows.Automation.TreeScope]::Children, $pinCond)
            if ($kids.Count -eq 6) { return @($kids) }
        }
    } catch { }
    return $null
}

$lastSeenCode = ''
$attemptsForCode = @{}
$lastAttemptTime = [datetime]::MinValue
$emptyStreak = 0
$lastWaitLog = [datetime]::MinValue
$lastFocusSeen = ''
$cooldownSeconds = 4
$maxAttempts = 3
$pollMs = 150
$cachedHelperPid = 0
$pidRefreshCounter = 0

$deadline = if ($Minutes -gt 0) { (Get-Date).AddMinutes($Minutes) } else { [datetime]::MaxValue }
$lifetimeDeadline = (Get-Date).AddHours(24)
$loopCount = 0

Write-Log ("AUTOFILL v6 START (minutes=$Minutes, 0=forever, poll=${pollMs}ms, cheap-gate=on)")

while ((Get-Date) -lt $deadline) {
    $loopCount++
    if ((Get-Date) -gt $lifetimeDeadline) { Write-Log 'lifetime 24h reached - exiting for a fresh instance'; break }
    if (($loopCount % 200) -eq 0) {
        try { if ((Get-Process -Id $PID).WorkingSet64 -gt 300MB) { Write-Log 'working set above 300MB - exiting for a fresh instance'; break } } catch { }
    }

    # ---------- READ the code ----------
    # Cheap gate first: the Apple helper owns a window only while the code dialog is on screen.
    # That check is a Win32 window enumeration (microseconds, no UI Automation), so the idle loop
    # stays essentially free; the expensive UIA work runs only during the few seconds a code is shown.
    if ($pidRefreshCounter -le 0 -or $cachedHelperPid -eq 0) {
        $helper = Get-Process iCloudPasswordsExtensionHelper -ErrorAction SilentlyContinue
        if ($helper) { $cachedHelperPid = [uint32]$helper.Id } else { $cachedHelperPid = 0 }
        $pidRefreshCounter = 40
    }
    $pidRefreshCounter--

    $dialogUp = $false
    if ($cachedHelperPid -ne 0) {
        try { $dialogUp = [AfNative]::HasVisibleWindow($cachedHelperPid) } catch { }
    }

    $code = $null
    if ($dialogUp) {
        try {
            $pc = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, [int]$cachedHelperPid)
            foreach ($w in $root.FindAll([System.Windows.Automation.TreeScope]::Children, $pc)) {
                foreach ($e in $w.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)) {
                    if ($e.Current.AutomationId -eq '1001') {
                        $d = ($e.Current.Name -replace '[^0-9]', '')
                        if ($d.Length -eq 6) { $code = $d }
                    }
                }
            }
        } catch { }
    }

    if ($code -and $code -ne $lastSeenCode) {
        $lastSeenCode = $code
        $emptyStreak = 0
        Write-Log ("CODE SEEN: $code")
    }
    if (-not $code -and $lastSeenCode) {
        Write-Log 'code dialog closed'
        $lastSeenCode = ''
    }

    # ---------- GUARD + WRITE ----------
    if ($code) {
        try {
            $focused = [System.Windows.Automation.AutomationElement]::FocusedElement
            $fClass = ''; $fId = ''; $fName = ''; $fWidth = 0
            try {
                $fClass = $focused.Current.ClassName
                $fId = $focused.Current.AutomationId
                $fName = $focused.Current.Name
                $fWidth = [int]$focused.Current.BoundingRectangle.Width
            } catch { }
            $focusTag = "$fClass/$fId/w=$fWidth"

            # locate the six Apple PIN inputs (class "PIN" from the extension popup HTML).
            # fast path first: search inside the foreground window only; fall back to the whole desktop.
            $pins = $null
            $how = ''
            try {
                $fgHwnd = [AfNative]::GetForegroundWindow()
                if ($fgHwnd -ne [IntPtr]::Zero) {
                    $fgEl = [System.Windows.Automation.AutomationElement]::FromHandle($fgHwnd)
                    if ($fgEl) {
                        $sub = $fgEl.FindAll([System.Windows.Automation.TreeScope]::Descendants, $pinCond)
                        if ($sub.Count -eq 6) { $pins = @($sub); $how = 'fg-window' }
                    }
                }
            } catch { }
            if (-not $pins) { $pins = Get-AllPins; if ($pins) { $how = 'tree' } }
            if (-not $pins -and $fClass -eq 'PIN') { $pins = Get-PinsFromFocus $focused; if ($pins) { $how = 'focus-parent' } }

            if ($pins -and $pins.Count -eq 6) {
                # all six must be really on screen (popup open) and empty
                $values = @(); $offscreen = 0; $visible = 0
                foreach ($p in $pins) {
                    $v = Get-Value $p; if ($null -eq $v) { $v = '' }
                    $values += $v
                    try { if ($p.Current.IsOffscreen) { $offscreen++ } else { $visible++ } } catch { }
                }
                $filled = ($values -join '')

                # focus must be either one of Apple's PIN inputs, or the small Chromium popup window.
                # Measured on this machine: extension popup ~752px wide, main browser window ~2593px wide.
                $focusIsPin = ($fClass -eq 'PIN')
                $focusIsPopup = ($fClass -eq 'Chrome_WidgetWin_1' -and $fWidth -gt 0 -and $fWidth -lt 1000)
                $fgInfo = ''
                try { $fgInfo = [AfNative]::ForegroundInfo() } catch { $fgInfo = "n/a: $($_.Exception.Message)" }
                $popupConfirmed = ($visible -eq 6 -and ($focusIsPin -or $focusIsPopup))

                if ($popupConfirmed -and $filled -eq '') { $emptyStreak++ } else { $emptyStreak = 0 }

                $tries = 0
                if ($attemptsForCode.ContainsKey($code)) { $tries = $attemptsForCode[$code] }
                $cooled = ((Get-Date) - $lastAttemptTime).TotalSeconds -ge $cooldownSeconds
                $ready = ($emptyStreak -ge 1 -and $tries -lt $maxAttempts -and $cooled)

                if ($ready) {
                    $attemptsForCode[$code] = $tries + 1
                    $lastAttemptTime = Get-Date
                    Write-Log ("INJECT attempt $($tries + 1)/$maxAttempts code=$code (pins via $how, visible=$visible, focusIsPopup=$focusIsPopup)")

                    $hwnd = [AfNative]::GetForegroundWindow()
                    $pidOwner = 0
                    $tid = [AfNative]::GetWindowThreadProcessId($hwnd, [ref]$pidOwner)
                    $oldHkl = [int64][AfNative]::GetKeyboardLayout($tid)
                    Write-Log ("foreground pid=$pidOwner thread=$tid layout=0x{0:X8}" -f $oldHkl)

                    # switch to en-US but do not wait a fixed 300ms - poll every 15ms and go as soon as it applied
                    if ($oldHkl -ne $enUsHkl) {
                        $sw = [System.Diagnostics.Stopwatch]::StartNew()
                        [void][AfNative]::PostMessage($hwnd, 0x0050, [IntPtr]::Zero, [IntPtr]$enUsHkl)
                        while ($sw.ElapsedMilliseconds -lt 400) {
                            if ([int64][AfNative]::GetKeyboardLayout($tid) -eq $enUsHkl) { break }
                            Start-Sleep -Milliseconds 15
                        }
                        $sw.Stop()
                        Write-Log ("layout switched to en-US in $($sw.ElapsedMilliseconds)ms")
                    }

                    # final safety re-check immediately before typing: never type if anything appeared meanwhile
                    $recheck = ''
                    foreach ($p in $pins) { $v = Get-Value $p; if ($null -eq $v) { $v = '' }; $recheck += $v }
                    if ($recheck -ne '') {
                        Write-Log 'aborted: PIN fields are no longer empty (manual typing?) - nothing was typed'
                        $emptyStreak = 0
                    } else {
                        $ok = [AfNative]::TypeDigits($code)
                        Start-Sleep -Milliseconds 250
                        Write-Log ("SendInput result=$ok")
                        if ($oldHkl -ne $enUsHkl) { [void][AfNative]::PostMessage($hwnd, 0x0050, [IntPtr]::Zero, [IntPtr]$oldHkl) }
                        $after = @()
                        foreach ($p in $pins) { $v = Get-Value $p; if ($null -eq $v) { $v = '' }; $after += $v }
                        Write-Log ("AFTER: fields='" + ($after -join '') + "'")
                    }
                } else {
                    if (((Get-Date) - $lastWaitLog).TotalSeconds -ge 2) {
                        $lastWaitLog = Get-Date
                        Write-Log ("waiting: code=$code focus=$focusTag pins=6 visible=$visible offscreen=$offscreen filled='$filled' focusIsPin=$focusIsPin fg='$fgInfo' focusIsPopup=$focusIsPopup")
                    }
                }
            } else {
                $emptyStreak = 0
                if (((Get-Date) - $lastWaitLog).TotalSeconds -ge 2) {
                    $lastWaitLog = Get-Date
                    $cnt = 0; if ($pins) { $cnt = $pins.Count }
                    Write-Log ("waiting: code=$code focus=$focusTag pinsLocated=$cnt (popup not open yet?)")
                }
            }
        } catch { }
    } else {
        $emptyStreak = 0
    }

    Start-Sleep -Milliseconds $pollMs
}
Write-Log 'AUTOFILL END'
