using System;
using System.Diagnostics;
using System.IO;

// Task Scheduler owns this GUI-subsystem process. Wait on the exact child
// handle to propagate exit status without a resident console or polling.
internal static class YasbStartup
{
    internal static ProcessStartInfo AppInfo(string root, string shell)
    {
        string app = Path.Combine(root, @"yasb\app");
        var info = new ProcessStartInfo(Path.Combine(app, "yasb.exe")) {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = app
        };
        info.EnvironmentVariables["YASB_CONFIG_HOME"] = Path.Combine(root, @"profiles\yasb");
        info.EnvironmentVariables["KOMOREBI_CONFIG_HOME"] = Path.Combine(root, @"profiles\komorebi");
        info.EnvironmentVariables["PORTABLE_DESKTOP_PWSH"] = shell;
        info.EnvironmentVariables["PATH"] = Path.Combine(root, @"runtime\bin") + ";" +
            Path.GetDirectoryName(shell) + ";" + Environment.GetEnvironmentVariable("PATH");
        return info;
    }

    private static int Main()
    {
        string root = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, @"..\.."));
        try {
            string shell = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                @"PowerShell\7\pwsh.exe");
            var info = AppInfo(root, shell);
            bool created;
            using (var instance = new System.Threading.Mutex(false, @"Local\PortableYasbStartup", out created)) {
                if (!created) return 0;
                using (var current = Process.GetCurrentProcess()) {
                    foreach (var p in Process.GetProcessesByName("yasb")) {
                        using (p) {
                            if (p.SessionId != current.SessionId) continue;
                            if (!String.Equals(p.MainModule.FileName, info.FileName, StringComparison.OrdinalIgnoreCase))
                                throw new InvalidOperationException("Another YASB installation is active.");
                            return 0;
                        }
                    }
                }
                using (var child = Process.Start(info)) {
                    child.WaitForExit();
                    if (child.ExitCode != 0) throw new InvalidOperationException("YASB exit " + child.ExitCode);
                }
            }
            return 0;
        } catch (Exception e) {
            try {
                string logs = Directory.CreateDirectory(Path.Combine(root, "logs")).FullName;
                File.AppendAllText(Path.Combine(logs, "yasb-startup-errors.txt"),
                    DateTime.UtcNow.ToString("o") + " " + e.Message + Environment.NewLine);
            } catch (IOException) { } catch (UnauthorizedAccessException) { }
            return 1;
        }
    }
}
