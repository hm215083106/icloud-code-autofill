// iCloudCodeWatch - tiny idle watchdog for the iCloud verification-code dialog.
//
// What it does (nothing else):
//   * sits idle, watching for a VISIBLE window owned by the Apple helper process
//     (= the 6-digit code dialog is on screen)
//   * when it appears, it launches the user's existing autofill script ONCE, hidden,
//     with -Minutes N
//   * the script exits by itself after N minutes; this watchdog also ends it early once
//     the dialog has been gone for a while
//
// The autofill script itself is never modified. This program only calls it.
//
// Idle cost matters here: this program runs from logon, so the poll loop must be cheap.
// Instead of enumerating every process (expensive), it enumerates top-level windows
// (microseconds) and remembers the process name of each PID it has ever seen owning a
// window. A full process lookup happens only rarely.
//
// NOTE: comments in this file are intentionally ASCII-only, because csc.exe on a
//       non-English Windows defaults to the ANSI codepage and non-ASCII comments can
//       swallow the following line.

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;

static class Program
{
    [DllImport("user32.dll")]
    static extern bool EnumWindows(EnumProc cb, IntPtr p);

    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);

    [DllImport("user32.dll")]
    static extern bool IsWindowVisible(IntPtr h);

    delegate bool EnumProc(IntPtr h, IntPtr p);

    // ---- defaults (overridable on the command line) ----
    static string targetProcess = "iCloudPasswordsExtensionHelper";
    static string scriptPath = @"D:\Deepseek Harness\icloud_autofill.ps1";
    static int minutes = 1;
    static int pollMs = 250;
    static int goneGraceSeconds = 15;
    static int fastExitBackoffSeconds = 60;
    static string logPath = @"C:\AutoPilot\logs\icloud-watch.log";
    static bool runOnce = false;

    static Process current = null;
    static DateTime lastLaunch = DateTime.MinValue;
    static DateTime lastSeen = DateTime.MinValue;
    static bool dialogWasUp = false;
    static DateTime backoffUntil = DateTime.MinValue;

    // pid -> process name cache, so we never have to enumerate all processes while idle
    static readonly Dictionary<uint, string> pidNames = new Dictionary<uint, string>();
    static readonly List<uint> visiblePids = new List<uint>();
    static readonly HashSet<uint> visibleSet = new HashSet<uint>();

    static void Log(string msg)
    {
        try
        {
            string dir = Path.GetDirectoryName(logPath);
            if (!string.IsNullOrEmpty(dir) && !Directory.Exists(dir)) Directory.CreateDirectory(dir);
            if (File.Exists(logPath) && new FileInfo(logPath).Length > 256 * 1024)
                File.Move(logPath, logPath + ".old");
            File.AppendAllText(logPath, "[" + DateTime.Now.ToString("MM-dd HH:mm:ss") + "] " + msg + Environment.NewLine);
        }
        catch { }
    }

    // Collect every PID that currently owns at least one visible top-level window.
    // This is the cheap part (microseconds). No UI Automation is involved.
    static void CollectVisiblePids()
    {
        visiblePids.Clear();
        EnumWindows(delegate(IntPtr h, IntPtr p)
        {
            if (IsWindowVisible(h))
            {
                uint pid;
                GetWindowThreadProcessId(h, out pid);
                if (pid != 0) visiblePids.Add(pid);
            }
            return true;
        }, IntPtr.Zero);
    }

    // true when the watched process owns a visible window right now
    static bool DialogIsUp()
    {
        CollectVisiblePids();
        visibleSet.Clear();

        foreach (uint pid in visiblePids)
        {
            if (visibleSet.Add(pid)) { }
            string name;
            if (!pidNames.TryGetValue(pid, out name))
            {
                // first time we see this PID own a window: look its name up once and remember it
                name = "";
                try
                {
                    using (Process q = Process.GetProcessById((int)pid)) { name = q.ProcessName; }
                }
                catch { }
                pidNames[pid] = name;
                if (string.Equals(name, targetProcess, StringComparison.OrdinalIgnoreCase))
                    Log("watched process appeared (pid " + pid + ")");
            }
            if (string.Equals(name, targetProcess, StringComparison.OrdinalIgnoreCase)) return true;
        }

        // keep the cache small: drop entries for PIDs that no longer exist
        if (pidNames.Count > 512)
        {
            List<uint> dead = new List<uint>();
            foreach (KeyValuePair<uint, string> kv in pidNames)
            {
                bool alive = false;
                try { using (Process q = Process.GetProcessById((int)kv.Key)) { alive = true; } }
                catch { }
                if (!alive) dead.Add(kv.Key);
            }
            foreach (uint pid in dead) pidNames.Remove(pid);
        }

        return false;
    }

    static void LaunchAutofill()
    {
        string args = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" + scriptPath + "\" -Minutes " + minutes;
        ProcessStartInfo psi = new ProcessStartInfo("powershell.exe", args);
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WindowStyle = ProcessWindowStyle.Hidden;
        current = Process.Start(psi);
        lastLaunch = DateTime.Now;
        Log("dialog detected -> launched autofill (pid " + current.Id + ", -Minutes " + minutes + ")");
    }

    static void Main(string[] args)
    {
        for (int i = 0; i < args.Length; i++)
        {
            string a = args[i];
            string v = (i + 1 < args.Length) ? args[i + 1] : null;
            switch (a)
            {
                case "--process": if (v != null) { targetProcess = v; i++; } break;
                case "--script": if (v != null) { scriptPath = v; i++; } break;
                case "--minutes": if (v != null) { minutes = int.Parse(v); i++; } break;
                case "--poll": if (v != null) { pollMs = int.Parse(v); i++; } break;
                case "--gone-grace": if (v != null) { goneGraceSeconds = int.Parse(v); i++; } break;
                case "--log": if (v != null) { logPath = v; i++; } break;
                case "--once": runOnce = true; break;
            }
        }

        // single instance guard: the scheduled task may be re-registered and started again
        bool createdNew = false;
        System.Threading.Mutex singleInstance = new System.Threading.Mutex(true, @"Local\iCloudCodeWatch.SingleInstance", out createdNew);
        if (!createdNew)
        {
            Log("another watchdog instance is already running - exiting");
            return;
        }

        Log("watchdog start: process=" + targetProcess + " script=" + scriptPath
            + " minutes=" + minutes + " poll=" + pollMs + "ms goneGrace=" + goneGraceSeconds + "s");

        while (true)
        {
            bool up = DialogIsUp();
            DateTime now = DateTime.Now;

            if (up)
            {
                if (!dialogWasUp) { dialogWasUp = true; Log("code dialog is on screen"); }
                lastSeen = now;
            }
            else if (dialogWasUp && (now - lastSeen).TotalSeconds > 2)
            {
                dialogWasUp = false;
                Log("code dialog closed");
            }

            bool running = false;
            if (current != null)
            {
                try
                {
                    running = !current.HasExited;
                    // if it died almost immediately (e.g. mutex taken by a manual instance), back off
                    if (!running && (now - lastLaunch).TotalSeconds < 3 && now >= backoffUntil)
                    {
                        backoffUntil = now.AddSeconds(fastExitBackoffSeconds);
                        Log("autofill exited immediately - backing off " + fastExitBackoffSeconds + "s");
                    }
                }
                catch { running = false; }
            }

            if (up && !running && now >= backoffUntil)
            {
                try { LaunchAutofill(); }
                catch (Exception ex) { Log("launch failed: " + ex.Message); backoffUntil = now.AddSeconds(30); }
                if (runOnce) { Log("--once: exiting"); return; }
            }

            if (!up && running && goneGraceSeconds > 0 && (now - lastSeen).TotalSeconds > goneGraceSeconds)
            {
                try { current.Kill(); Log("dialog gone for " + goneGraceSeconds + "s - ended autofill early"); }
                catch (Exception ex) { Log("could not end autofill: " + ex.Message); }
            }

            System.Threading.Thread.Sleep(pollMs);
        }
    }
}
