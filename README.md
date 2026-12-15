<div align="center">

<img src="docs/banner.svg" alt="iCloud Code AutoFill" width="100%">

**Your iPhone buzzes. A six-box dialog appears. The code gets typed for you.**

[![Platform](https://img.shields.io/badge/platform-Windows%2010%20%2F%2011-0078d4?logo=windows&logoColor=white)](#quick-start)
[![Windows PowerShell](https://img.shields.io/badge/Windows%20PowerShell-5.1-5391FE?logo=powershell&logoColor=white)](#quick-start)
[![Zero dependencies](https://img.shields.io/badge/dependencies-none-2ea44f)](#why-this-one-and-what-already-existed)
[![License MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

UI Automation · IME safe · no OCR · no screen capture · no admin install

[Quick start](#quick-start) · [How it works](#how-it-works) · [Why this one](#why-this-one-and-what-already-existed) · [Safety](#safety-does-it-ever-type-into-the-wrong-place) · [Troubleshooting](#troubleshooting) · [中文说明](#中文说明)

</div>

---

## The problem

When you use **iCloud Passwords / Apple Passwords** in a browser on Windows, Apple asks you to verify with the 6-digit code that shows up on your iPhone. The Windows helper then shows a small dialog with that same code, and you are supposed to read it and type it into six little boxes.

For anyone using a Chinese / Japanese / Korean IME this is worse than it sounds: the boxes are a `PIN`-typed HTML input, the IME swallows the digits, you get full-width characters, and the whole thing has to be retyped.

This project removes that step. It watches for the dialog, reads the code (plus a second later, when the dialog closes), and types it into the six boxes — **with the keyboard layout temporarily switched to `en-US` so the IME cannot interfere** — then puts your layout back.

You still click the extension icon yourself. You do not touch the six boxes.

## Features

| | |
|---|---|
| **Reads via UI Automation** | Apple marks the dialog `WDA_MONITOR`, so screen capture and OCR see a blank box. Its accessibility tree is still readable: one element with `AutomationId = 1001` holds the code. No screenshots, no OCR, no ML, no network. |
| **Language independent** | Digits are extracted with a regex, so it works with Apple's dialog in Chinese, English, Japanese… — not only English. |
| **IME safe** | The foreground thread's keyboard layout is switched to `en-US` right before typing and restored right after, so `SendInput` digits are never eaten by a CJK IME. |
| **Guard chain before every keystroke** | All six `PIN` inputs must be locatable **and** empty, **and** focus must be inside Apple's own popup — otherwise nothing is typed. Re-checked a second time microseconds before typing. |
| **Bounded retries** | 4 s cooldown, at most 3 attempts per code. It never loops forever on a stale dialog. |
| **Essentially free when idle** | The idle loop only enumerates top-level windows (microseconds). UI Automation runs solely during the few seconds a code is on screen. Measured cost: ~0 % CPU, ~30 MB RSS while idle. |
| **Nothing resident** | A 10 KB windowless watchdog starts the filling script *only while the dialog is open* and ends it 15 s after the dialog closes. No long-lived process, no polling daemon in your tray. |
| **Self-cleaning** | Single-instance mutex, 1-minute run limit, 24-hour lifetime cap, 300 MB memory guard, rotating logs. |
| **No admin, no service, no driver** | One scheduled task per user (logon trigger), one folder under `%LOCALAPPDATA%`. |

## Quick start

Requirements: **Windows 10/11**, **Windows PowerShell 5.1** (built in), .NET Framework 4.x (built in — `csc.exe` is used to compile the 10 KB watchdog), and **iCloud for Windows with Passwords enabled** (or Apple's *iCloud Passwords* browser extension) in Edge, Chrome or any Chromium browser.

```powershell
git clone https://github.com/hm215083106/icloud-code-autofill.git
cd icloud-code-autofill
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
```

The installer copies the two source files to `%LOCALAPPDATA%\iCloudCodeAutoFill`, compiles the watchdog as a windowless binary, registers the logon scheduled task `iCloudCodeAutoFill`, and starts it once. Nothing is installed system-wide and no elevation prompt appears.

To try it by hand first (no install at all):

```powershell
# terminal 1 - watch for the dialog and fill it for the next 10 minutes
powershell -NoProfile -ExecutionPolicy Bypass -File .\src\icloud_autofill.ps1 -Minutes 10

# terminal 2 - optional: watch the log
Get-Content .\autofill.log -Wait
```

Then open the iCloud Passwords extension in your browser and let it ask for the code.

Uninstall:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Uninstall
```

## How it works

```
  you click the iCloud Passwords extension icon
                │
                ▼
  iCloudPasswordsExtensionHelper.exe shows the "verify" dialog
                │
                ▼
  watchdog (iCloudCodeWatch.exe, windowless, idle at ~0 % CPU)
      │  EnumWindows(): does that process own a visible window?      ← cheap gate, microseconds
      │  yes → start the filling script once, hidden, -Minutes 1
      ▼
  icloud_autofill.ps1
      │  read   : UIA descendant with AutomationId=1001 → "492 705" → 492705
      │  verify : six ClassName='PIN' inputs found? all empty? focus inside Apple's popup?
      │           (popup is the small Chromium window < 1000 px wide, or a PIN input)
      │  switch : keyboard layout of the foreground thread → en-US (polled, usually 0-30 ms)
      │  re-check: still empty? then SendInput the six digits
      │  restore: original layout, log the resulting field values
      ▼
  dialog gone for 15 s → watchdog ends the script
```

Everything is local. There is no network code in either file.

## Safety: does it ever type into the wrong place?

This is the only thing that matters for a tool that injects keystrokes, so here is exactly what is checked before anything is typed:

1. a 6-digit code is currently on screen in Apple's helper dialog;
2. **all six** `PIN` inputs are locatable in the UI Automation tree (not 1, not 5 — exactly 6);
3. all six are **empty** and **visible**;
4. the foreground element is either one of those `PIN` inputs, or the small Chromium popup window (`Chrome_WidgetWin_1`, width < 1000 px) — a full browser window, a game, a terminal, or anything else is rejected;
5. immediately before typing, the six fields are re-read: if a single character appeared in the meantime (you started typing by hand), the injection is cancelled.

If any check fails, the script logs `waiting: …` and does nothing. It cannot type into a browser address bar, a chat window, or a console, because keystrokes are only emitted while the guard chain holds.

## Privacy & logs

Both files are readable end to end — they are ~300 and ~225 lines, no dependencies, no binary blobs.

Two honest notes about the logs, because you deserve to know what a tool like this writes to disk:

* `autofill.log` records the code it saw (`CODE SEEN: 492705`) and what ended up in the boxes. It lives next to the installed script, rotates at 512 KB, and is deleted by `-Uninstall`.
* `watch.log` records only *when* the dialog appeared and disappeared.

If you would rather not have codes on disk, delete the two `Add-Content`/`File.AppendAllText` log lines — nothing else depends on them. No code, password or keystroke is ever sent anywhere.

## Configuration

`src/icloud_autofill.ps1` arguments:

| Argument | Default | Meaning |
|---|---|---|
| `-Minutes` | `0` | run for N minutes, `0` = until stopped |
| `-LogFile` | next to the script | log destination (the installer points this at `%LOCALAPPDATA%\iCloudCodeAutoFill`) |

Tunables at the top of the loop: `$cooldownSeconds = 4`, `$maxAttempts = 3`, `$pollMs = 150`.

`src/iCloudCodeWatch.cs` arguments (what the scheduled task passes):

| Argument | Default | Meaning |
|---|---|---|
| `--process` | `iCloudPasswordsExtensionHelper` | process whose visible window means "dialog is up" |
| `--script` | — | the filling script to launch |
| `--minutes` | `1` | how long the filling script is allowed to live |
| `--gone-grace` | `15` | end the filling script N seconds after the dialog disappears |
| `--log` | `.\watch.log` | watchdog log |
| `--poll` | `250` | poll interval in ms |
| `--once` | off | exit after the first launch (useful for testing) |

## Why this one? (and what already existed)

Before publishing I looked for prior art. There is very little, and most of it is for macOS:

| Project | Platform | Reads the code how | Notes |
|---|---|---|---|
| [chambres/icloudsolver](https://github.com/chambres/icloudsolver) | Windows, Go | `EnumChildWindows` on the `#32770` dialog, regex on control text; types with `keybd_event` | closest Windows cousin; no focus/popup guard, no IME handling, needs `go build`, startup-folder shortcut |
| [dddd-zdf/icloud-chrome-verification](https://github.com/dddd-zdf/icloud-chrome-verification) | Windows, PowerShell | UI Automation | **Chrome only**, requires launching Chrome through a wrapper `.cmd`/patched shortcut, requires the dialog **in English**, one attempt per run, no watchdog |
| [youngfarmer00/icloud-passwords-autofill](https://github.com/youngfarmer00/icloud-passwords-autofill) | **macOS**, Swift | Accessibility API | same idea, other OS |
| [filippohl785/code-fill-for-icloud](https://github.com/filippohl785/code-fill-for-icloud) | **macOS**, menu bar | Accessibility | same idea, other OS |
| [kiiki290/patch-icloud-secd-com](https://github.com/kiiki290/patch-icloud-secd-com) | Windows | — | complementary: fixes the case where the dialog never appears at all |
| [MehdiMamas/passbridge](https://github.com/MehdiMamas/passbridge) | Windows/macOS, extension | — | different layer: a full alternative extension, does not fill Apple's code dialog |

What this one adds on top of the two Windows projects: IME-safe layout switching, the full guard chain (six inputs + visibility + popup focus + pre-type re-check), bounded retries, working in **any language and any Chromium browser (Edge included)** without changing your browser shortcut, and a windowless watchdog so nothing runs while you are not logging in.

It is not a research prototype: it has been the daily driver on one Windows 11 machine since **September 2026** — the `As of` line in [CHANGELOG.md](CHANGELOG.md) keeps that honest.

## Limitations (read before filing an issue)

* **You still click the extension icon.** Apple shows the code only after that; this tool fills the boxes, it does not bypass verification.
* The six boxes must be reachable by UI Automation. If Apple changes `AutomationId`, `ClassName='PIN'`, or the popup's process name, `waiting: …` lines in the log will tell you exactly which check failed — that log is the fastest bug report.
* Only Chromium-family popups are recognised as "the popup" (Edge, Chrome, Brave, Vivaldi). A Firefox or Safari-style dialog is a different shape and is not supported yet.
* One account, one machine: it is a user-session tool, not a fleet product.
* If the code dialog never even appears, that is a different bug — see [kiiki290/patch-icloud-secd-com](https://github.com/kiiki290/patch-icloud-secd-com).

## Troubleshooting

| Symptom | What the log says | Fix |
|---|---|---|
| nothing happens at all | nothing | is the watchdog running? `Get-Process iCloudCodeWatch`; is the task enabled? `Get-ScheduledTask iCloudCodeAutoFill` |
| `pinsLocated=0` | popup not open | click the extension icon so the six boxes are on screen |
| `focusIsPopup=False`, keeps waiting | focus is in the full browser window | click once inside the first box, or inside the extension popup |
| `aborted: PIN fields are no longer empty` | you typed something | it refused, by design; clear the boxes and let the cooldown pass |
| digits appear as full-width/duplicated | — | an IME still won; check `layout switched to en-US in Nms` in the log; report your IME name |
| `FATAL: the native helper class failed to compile` | `Add-Type` failed | run the script once by hand in that PowerShell to see the compile error |

## 中文说明

**解决什么问题**：Windows 上用 iCloud 密码 / 苹果密码扩展时,浏览器要你输入 iPhone 上显示的 6 位验证码,Windows 端会弹出一个小窗显示同一个码,你得自己读出来再填进六个小方框。中文输入法下这六个框还会吞掉数字、变成全角,非常烦。

**这个项目做的事**:检测到那个弹窗后,通过 UI Automation 把验证码读出来(苹果给窗口加了 `WDA_MONITOR`,截屏和 OCR 都看不到,但无障碍树是能读的),临时把键盘布局切成 `en-US`——所以中文输入法抢不走数字——再用 `SendInput` 打进那六个框,然后把布局切回原样。**扩展图标还是要你自己点**,它只负责填码。

**为什么不乱打**:打字前必须同时满足——六个 `PIN` 输入框全部找到、全部为空、且焦点在苹果自己的弹窗里(宽度 < 1000px 的 Chromium 小窗或某个 PIN 框);打字前 0.1 秒再复查一次,期间只要你手动输入了一个字符就立刻放弃。冷却 4 秒,同一个码最多试 3 次。

**安装**:`powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1`(装到 `%LOCALAPPDATA%\iCloudCodeAutoFill`,注册一个登录触发的计划任务,不需要管理员)。卸载加 `-Uninstall`。

**代价**:空闲时几乎不耗电——守护进程只是一个 10KB 的无窗口小程序,每 250ms 枚举一次顶层窗口(微秒级),只在弹窗出现的那几秒才拉起填充脚本、弹窗消失 15 秒后就结束它。没有常驻托盘、没有服务、没有驱动、没有网络访问。

**关于日志**:`autofill.log` 会记录它看到的验证码(方便排错),如果你想避免验证码落盘,删掉那两行日志代码即可,不影响功能。

## License

[MIT](LICENSE) · not affiliated with Apple. Use at your own risk; it types into windows, so read [Safety](#safety-does-it-ever-type-into-the-wrong-place) first.