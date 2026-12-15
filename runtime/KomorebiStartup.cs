using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;
using System.Threading;
using Microsoft.Win32.SafeHandles;

internal static class KomorebiStartup
{
    private const string StartCommand = "Start -ManagedStartup";
    private const string Lifecycle = @"Local\PortableKomorebiDesktopLifecycle";
    private const string EventPrefix = @"Local\PortableKomorebiDesktop";
    private static readonly string Runtime = Path.GetDirectoryName(AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\'));

    [DllImport("user32.dll")]
    private static extern IntPtr GetShellWindow();

    [DllImport("kernel32.dll")]
    private static extern ulong GetTickCount64();

    private static readonly string Home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    private static readonly string Bin = Path.Combine(Runtime, "bin");
    private static readonly string Profile = Path.GetFullPath(Path.Combine(Runtime, "..", "profiles", "komorebi"));
    private static readonly string Tools = Bin;
    private static readonly string Whkd = Path.Combine(Bin, "whkd.exe");
    private static readonly string Keys = Path.Combine(Profile, "whkdrc");
    private static readonly int Session = Process.GetCurrentProcess().SessionId;

    private static bool Running(string name)
    {
        bool found = false;
        foreach (var p in Process.GetProcessesByName(name))
            using (p) { if (p.SessionId == Session) found = true; }
        return found;
    }

    private static string FindAutoHotkey()
    {
        foreach (var root in new[] {
            Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs")
        }) {
            string path = Path.Combine(root, @"AutoHotkey\v2\AutoHotkey64.exe");
            if (File.Exists(path)) return path;
        }
        return null;
    }

    // Optional dependency, scoped to this installation and daemon. Never stop by name.
    private static Process StartDesktopHotkeys(int daemonId)
    {
        try {
            string exe = FindAutoHotkey();
            string script = Path.Combine(Runtime, "AltResize.ahk");
            if (exe == null || !File.Exists(script)) {
                Log("Desktop hotkeys unavailable: missing AutoHotkey v2 or AltResize.ahk");
                return null;
            }
            return Process.Start(new ProcessStartInfo(exe,
                "/restart /ErrorStdOut \"" + script + "\" " + daemonId) {
                WorkingDirectory = Runtime, UseShellExecute = false, CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden
            });
        }
        catch (Exception e) { Log("Desktop hotkeys unavailable: " + e.Message); return null; }
    }

    private static void StopDesktopHotkeys(Process child)
    {
        if (child == null) return;
        using (child) {
            try {
                // The dedicated script owns no data or pending writes. Kill only the process
                // handle returned by our own Start, never other scripts sharing this interpreter.
                if (!child.HasExited) {
                    child.Kill();
                    if (!child.WaitForExit(1500)) Log("Desktop hotkey exit timed out");
                }
            } catch (InvalidOperationException) { }
            catch (System.ComponentModel.Win32Exception e) { Log("Desktop hotkeys: " + e.Message); }
        }
    }

    private static int Main()
    {
        try
        {
            bool created;
            using (var instance = new Mutex(false, EventPrefix + "TaskHost", out created))
            {
                if (!created) return 0;
                return Run();
            }
        }
        catch (Exception error)
        {
            try { Log(error.Message); } catch (IOException) { }
            return 1;
        }
    }

    private static int Run()
    {
        using (var restore = new EventWaitHandle(false, EventResetMode.ManualReset, EventPrefix + "Stop"))
        using (var halt = new EventWaitHandle(false, EventResetMode.ManualReset, EventPrefix + "Halt"))
        using (var reload = new EventWaitHandle(false, EventResetMode.AutoReset, EventPrefix + "ReloadHotkeys"))
        {
            Log("Waiting for Explorer");
            var stopSignals = new WaitHandle[] { restore, halt };
            var wait = Stopwatch.StartNew();
            int reason = WaitHandle.WaitTimeout;
            while (GetShellWindow() == IntPtr.Zero && wait.ElapsedMilliseconds < 20000)
            {
                reason = WaitHandle.WaitAny(stopSignals, 150);
                if (reason != WaitHandle.WaitTimeout) return CompleteStop();
            }
            if (GetShellWindow() == IntPtr.Zero) throw new InvalidOperationException("Explorer did not become ready");
            Log("Explorer ready");
            reason = WaitHandle.WaitAny(stopSignals, 0);
            if (reason != WaitHandle.WaitTimeout) return CompleteStop();

            bool started = false;
            try
            {
                string[] ids;
                try { ids = StartDesktop(); }
                catch (InvalidOperationException error)
                {
                    Log("First launch attempt failed: " + error.Message);
                    reason = WaitHandle.WaitAny(stopSignals, 250);
                    if (reason != WaitHandle.WaitTimeout) return CompleteStop();
                    ids = RunScript(StartCommand).Split(',');
                }
                started = true;
                if (ids.Length != 3) throw new InvalidOperationException("Unexpected startup response");
                using (var daemon = OpenProcess(ids[0], "komorebi"))
                using (var bridge = OpenProcess(ids[2], "KomorebiTouchpadPan"))
                using (var daemonExit = new ProcessExit(daemon))
                using (var bridgeExit = new ProcessExit(bridge))
                {
                    var keys = OpenProcess(ids[1], "whkd");
                    Process hotkeys = null;
                    try
                    {
                        Log("Ready: " + string.Join(",", ids));
                        hotkeys = StartDesktopHotkeys(daemon.Id);
                        bool restartedScript = false;
                        var lastRecovery = Stopwatch.StartNew();
                        bool recoveredHotkeys = false;
                        for (;;)
                        {
                            using (var keysExit = new ProcessExit(keys))
                            using (var scriptExit = hotkeys == null ? null : new ProcessExit(hotkeys)) {
                                var signals = new WaitHandle[] { restore, halt, daemonExit, bridgeExit, reload, keysExit, scriptExit };
                                if (scriptExit == null) Array.Resize(ref signals, 6);
                                reason = WaitHandle.WaitAny(signals);
                            }
                            if (reason == 6) {
                                int code = hotkeys.ExitCode;
                                hotkeys.Dispose();
                                hotkeys = null;
                                Log("Desktop hotkeys exited: " + code);
                                // Honor an explicit exit. Allow one recovery for an abnormal exit.
                                if (code != 0 && !restartedScript) {
                                    restartedScript = true;
                                    hotkeys = StartDesktopHotkeys(daemon.Id);
                                }
                                continue;
                            }
                            if (reason < 2) break;
                            if (reason < 4) throw new InvalidOperationException(reason == 2 ? "Komorebi exited" : "Touchpad bridge exited");
                            if (reason == 5 && recoveredHotkeys && lastRecovery.ElapsedMilliseconds < 10000)
                                throw new InvalidOperationException("WHKD exited again");
                            var replacement = OpenProcess(RunScript("ReloadHotkeys -ManagedStartup"), "whkd");
                            keys.Dispose();
                            keys = replacement;
                            Log("WHKD " + (reason == 4 ? "reloaded: " : "recovered: ") + keys.Id);
                            recoveredHotkeys = reason == 5;
                            if (recoveredHotkeys) lastRecovery.Restart();
                        }
                    }
                    finally { StopDesktopHotkeys(hotkeys); keys.Dispose(); }
                }
                started = false;
                return CompleteStop();
            }
            finally
            {
                if (started) RunScript("Stop -ManagedCleanup");
            }
        }
    }

    private static Process Launch(string path, string arguments, bool capture, string readyToken = null)
    {
        var info = new ProcessStartInfo(path, arguments) {
            WorkingDirectory = Home, UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardOutput = capture, RedirectStandardError = capture
        };
        info.EnvironmentVariables["KOMOREBI_CONFIG_HOME"] = Profile;
        info.EnvironmentVariables["WHKD_CONFIG_HOME"] = Profile;
        info.EnvironmentVariables["KOMOREBI_TRIAL_LOG_DIR"] = Path.Combine(Runtime, "logs");
        info.EnvironmentVariables["RUST_LOG"] = "warn";
        info.EnvironmentVariables["PATH"] = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
            @"PowerShell\7") + ";" + Tools + ";" + info.EnvironmentVariables["PATH"];
        if (readyToken != null) info.EnvironmentVariables["KOMOREBI_STARTUP_TOKEN"] = readyToken;
        return Process.Start(info);
    }

    private static string Probe(string path, string args, int timeout)
    {
        using (var child = Launch(path, args, true))
        {
            var output = child.StandardOutput.ReadToEndAsync();
            var error = child.StandardError.ReadToEndAsync();
            if (!child.WaitForExit(timeout)) {
                child.Kill();
                throw new InvalidOperationException(args + " timed out");
            }
            if (!System.Threading.Tasks.Task.WaitAll(new System.Threading.Tasks.Task[] { output, error }, 2000))
                throw new InvalidOperationException(args + " output did not close");
            if (child.ExitCode != 0) throw new InvalidOperationException(args + ": " + error.Result.Trim());
            return output.Result;
        }
    }

    private static string StateOption()
    {
        // A same-boot restart should retain the layout. HWNDs from before
        // boot are meaningless even if the OS has recycled their values.
        string state = Path.Combine(Path.GetTempPath(), "komorebi.state.json");
        if (File.Exists(state) && File.GetLastWriteTimeUtc(state) <
            DateTime.UtcNow.AddMilliseconds(-(double)GetTickCount64()))
        {
            Log("Ignoring pre-boot window handles");
            return " --clean-state";
        }
        return "";
    }

    private static void WaitForDaemon(Process daemon, EventWaitHandle ready, string cli)
    {
        using (var exited = new ProcessExit(daemon))
        {
            int which = WaitHandle.WaitAny(new WaitHandle[] { exited, ready }, 15000);
            if (which == 0) throw new InvalidOperationException("Daemon exited before ready");
            if (which == WaitHandle.WaitTimeout) Log("Readiness event timed out, checking the command socket");
        }
        // The event prevents probing a socket that has only been bound. Still
        // require one valid reply, including when recovering an older binary.
        string state = Probe(cli, "state", 3000);
        if (!Regex.IsMatch(state, "\"monitors\"\\s*:\\s*\\{[^{}]*?\"elements\"\\s*:\\s*\\[\\s*\\{"))
            throw new InvalidOperationException("No active monitor reported");
    }

    private static string[] StartDesktop()
    {
        // Only a clean launch is eligible. Keep the original reconciliation path
        // for an already running or partially restored desktop.
        bool cleanup = false;
        using (var lifecycle = new Mutex(false, Lifecycle))
        {
            try { if (!lifecycle.WaitOne(0)) throw new InvalidOperationException("Desktop operation in progress"); }
            catch (AbandonedMutexException) { }
            try
            {
                if (!Running("komorebi") && !Running("whkd") && !Running("KomorebiTouchpadPan"))
                {
                    try { return StartClean(); }
                    catch (Exception e) { cleanup = true; Log("Native startup failed: " + e.Message); }
                }
            }
            finally { lifecycle.ReleaseMutex(); }
        }
        // Recovery takes the same lifecycle mutex. Never wait for it while holding the mutex.
        if (cleanup) RunScript("Stop -ManagedCleanup");
        Log("Using PowerShell recovery");
        return RunScript(StartCommand).Split(',');
    }

    private static string[] StartClean()
    {
        string cli = Path.Combine(Tools, "komorebic.exe");
        string config = Path.Combine(Profile, "komorebi.json");
        string bridge = Path.Combine(Bin, "KomorebiTouchpadPan.exe");
        string wm = Path.Combine(Bin, "komorebi.exe");
        foreach (var file in new [] { cli, wm, Whkd, config, bridge, Path.Combine(Runtime, "FocusScrollingColumn.ps1"),
            Path.Combine(Tools, "komorebic-no-console.exe"), Path.Combine(Bin, "komorebi-shortcuts.exe"), Path.Combine(Profile, "save-komorebi-window-modes.ps1"),
            Path.Combine(Bin, "komorebi-window-action.exe"), Path.Combine(Bin, "komorebi-empty-workspace.exe"), Path.Combine(Bin, "komorebi-remember-float.exe") })
            if (!File.Exists(file)) throw new FileNotFoundException(file);
        if (!File.Exists(Keys)) throw new FileNotFoundException(Keys);
        Log("Native launch");
        string token = Guid.NewGuid().ToString("N");
        using (var ready = new EventWaitHandle(false, EventResetMode.ManualReset, @"Local\KomorebiReady-" + token))
        using (var daemon = Launch(wm, "--config=\"" + config + "\" --workspace-animation" + StateOption(), false, token))
        {
            WaitForDaemon(daemon, ready, cli);
            Log("Daemon ready");
            Probe(cli, "animation-duration 175", 4000);
            Probe(cli, "animation-duration 140 --animation-type movement", 4000);
            Probe(cli, "animation-duration 140 --animation-type transparency", 4000);
            using (var keys = Launch(Whkd, "--config=\"" + Keys + "\"", false))
            using (var pan = Launch(bridge, "", false))
            {
                if (pan.WaitForExit(300) || keys.HasExited) throw new InvalidOperationException("Desktop component exited");
                Probe(bridge, "--self-test-link", 4000);
                if (daemon.HasExited || keys.HasExited || pan.HasExited) throw new InvalidOperationException("Desktop not stable");
                string detail = string.Format("Desktop daemon {0}, whkd {1}, bridge {2}", daemon.Id, keys.Id, pan.Id);
                File.WriteAllText(Path.Combine(Runtime, "trial-status.json"),
                    "{\"phase\":\"running\",\"detail\":\"" + detail + "\",\"updated\":\"" + DateTimeOffset.UtcNow.ToString("o") + "\"}");
                return new [] { daemon.Id.ToString(), keys.Id.ToString(), pan.Id.ToString() };
            }
        }
    }

    private static int CompleteStop()
    {
        RunScript("Stop -ManagedCleanup");
        Log("Stopped");
        return 0;
    }

    private static string RunScript(string mode)
    {
        string result = Path.Combine(Path.GetTempPath(), "komorebi-task-" + Guid.NewGuid().ToString("N") + ".txt");
        var info = new ProcessStartInfo
        {
            FileName = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), @"PowerShell\7\pwsh.exe"),
            Arguments = "-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"" +
                Path.Combine(Runtime, "WorkspacePanTrial.ps1") + "\" -Mode " + mode + " -ManagedResult \"" + result + "\"",
            WorkingDirectory = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            UseShellExecute = false,
            CreateNoWindow = true
        };
        try
        {
            using (var process = Process.Start(info))
            {
                // The recovery script may wait on the mutex, daemon and four probes,
                // then unwind its own children. Keep the outer deadline strictly later.
                if (!process.WaitForExit(mode.StartsWith("Start ") ? 90000 : 60000))
                {
                    process.Kill();
                    throw new TimeoutException("PowerShell operation timed out: " + mode);
                }
                if (process.ExitCode != 0)
                    throw new InvalidOperationException(mode + " returned " + process.ExitCode + ". See trial-status.json and logs/startup.stderr.txt");
                return File.Exists(result) ? File.ReadAllText(result).Trim() : "";
            }
        }
        finally { File.Delete(result); }
    }

    private static Process OpenProcess(string id, string name)
    {
        var process = Process.GetProcessById(int.Parse(id));
        try
        {
            using (var current = Process.GetCurrentProcess())
            {
                if (process.SessionId == current.SessionId && process.ProcessName == name &&
                    String.Equals(process.MainModule.FileName, Path.Combine(Bin, name + ".exe"),
                        StringComparison.OrdinalIgnoreCase)) return process;
            }
            throw new InvalidOperationException("Expected process was not started: " + name);
        }
        catch { process.Dispose(); throw; }
    }

    private static readonly object LogLock = new object();
    private static void Log(string message)
    {
        lock (LogLock) WriteLog(message);
    }

    private static void WriteLog(string message)
    {
        string directory = Path.GetFullPath(Path.Combine(Runtime, "..", "logs"));
        try {
            Directory.CreateDirectory(directory);
            string path = Path.Combine(directory, "task-launcher.log");
            if (File.Exists(path) && new FileInfo(path).Length > 1024 * 1024) {
                File.Copy(path, path + ".previous", true);
                File.WriteAllText(path, "");
            }
            File.AppendAllText(path, DateTimeOffset.Now.ToString("o") + " " + message + Environment.NewLine);
        } catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private sealed class ProcessExit : WaitHandle
    {
        internal ProcessExit(Process process)
        {
            SafeWaitHandle = new SafeWaitHandle(process.Handle, false);
        }
    }
}
