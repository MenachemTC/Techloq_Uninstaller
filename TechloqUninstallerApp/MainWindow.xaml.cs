using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows;

namespace TechloqUninstaller;

public partial class MainWindow : Window
{
    private Process? activeProcess;
    private readonly string scriptsDirectory;
    private bool criticalOperation;

    public MainWindow()
    {
        InitializeComponent();
        scriptsDirectory = ExtractScripts();
        Closing += OnWindowClosing;
        AppendLog("Ready. Scripts extracted to " + scriptsDirectory);
        AppendCurrentState();
    }

    private static string ExtractScripts()
    {
        var root = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData),
            "TechloqUninstaller", "Scripts", "1.3.0");
        Directory.CreateDirectory(root);
        var assembly = Assembly.GetExecutingAssembly();
        const string prefix = "TechloqUninstaller.Scripts.";
        foreach (var resource in assembly.GetManifestResourceNames().Where(name => name.StartsWith(prefix, StringComparison.Ordinal)))
        {
            using var input = assembly.GetManifestResourceStream(resource)!;
            using var output = File.Create(Path.Combine(root, resource[prefix.Length..]));
            input.CopyTo(output);
        }
        CleanupOldExtractionDirectories(Path.GetDirectoryName(root)!, Path.GetFileName(root));
        return root;
    }

    private static void CleanupOldExtractionDirectories(string parent, string current)
    {
        if (File.Exists(@"C:\Techloq-OneReboot\State.json")) return;
        try
        {
            foreach (var directory in Directory.GetDirectories(parent).OrderByDescending(Directory.GetLastWriteTimeUtc).Skip(2))
                if (!string.Equals(Path.GetFileName(directory), current, StringComparison.OrdinalIgnoreCase)) Directory.Delete(directory, true);
        }
        catch { }
    }

    private void Scan_Click(object sender, RoutedEventArgs e) => RunScript(
        "Techloq-PreUninstall-Inventory.ps1", "Inventory", false,
        "-OutputPath", Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "TechloqUninstaller", "Inventory.json"));

    private void Uninstall_Click(object sender, RoutedEventArgs e)
    {
        if (MessageBox.Show("This permanently removes the known Techloq components after a protected reboot workflow. Continue?", "Final uninstall warning", MessageBoxButton.YesNo, MessageBoxImage.Warning) == MessageBoxResult.Yes)
            RunScript("Techloq-OneReboot-Uninstaller.ps1", "Full uninstall preparation", true, "-RebootNow");
    }

    private void Cleanup_Click(object sender, RoutedEventArgs e)
    {
        if (MessageBox.Show("Run canonical cleanup immediately without deploying a new policy or rebooting?", "Run cleanup only", MessageBoxButton.YesNo, MessageBoxImage.Warning) == MessageBoxResult.Yes)
            RunScript("Techloq-PostBoot-Cleanup-Recovery.ps1", "Cleanup", false, "-Mode", "ManualCleanup");
    }

    private void Diagnose_Click(object sender, RoutedEventArgs e) => RunScript("Techloq-Recovery-Diagnose.ps1", "Recovery diagnosis", false);

    private void Recovery_Click(object sender, RoutedEventArgs e)
    {
        if (MessageBox.Show("Remove only the exact saved temporary policy and SYSTEM cleanup task? This does not run Techloq product cleanup.", "Explicit recovery", MessageBoxButton.YesNo, MessageBoxImage.Warning) == MessageBoxResult.Yes)
            RunScript("Techloq-Recovery-Diagnose.ps1", "Explicit policy/task recovery", false, "-RemovePolicyAndTask");
    }

    private void Status_Click(object sender, RoutedEventArgs e) => AppendCurrentState();

    private void AppendCurrentState()
    {
        foreach (var path in new[]
        {
            @"C:\Techloq-OneReboot\State.json",
            @"C:\Techloq-OneReboot\Techloq-Removal-Result.txt",
            @"C:\Techloq-OneReboot\PostRemoval-Verification.json",
            @"C:\Techloq-OneReboot\Techloq-Removal.log"
        })
            AppendLog(File.Exists(path) ? $"FOUND: {path}\n{ReadTail(path)}" : $"ABSENT: {path}");
    }

    private static string ReadTail(string path)
    {
        try { var text = File.ReadAllText(path); return text.Length > 12000 ? text[^12000..] : text; }
        catch (Exception ex) { return ex.Message; }
    }

    private async void RunScript(string scriptName, string operationName, bool critical, params string[] arguments)
    {
        if (activeProcess is { HasExited: false }) { AppendLog("Another operation is running."); return; }
        var scriptPath = Path.Combine(scriptsDirectory, scriptName);
        if (!File.Exists(scriptPath)) { AppendLog("ERROR: Missing script " + scriptPath); return; }
        criticalOperation = critical;
        SetRunningState(true, !critical, operationName);
        var startInfo = new ProcessStartInfo
        {
            FileName = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe"),
            WorkingDirectory = scriptsDirectory,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };
        foreach (var argument in new[] { "-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", scriptPath }) startInfo.ArgumentList.Add(argument);
        foreach (var argument in arguments) startInfo.ArgumentList.Add(argument);
        var process = new Process { StartInfo = startInfo, EnableRaisingEvents = true };
        activeProcess = process;
        process.OutputDataReceived += (_, e) => { if (e.Data != null) Dispatcher.BeginInvoke(() => AppendLog(e.Data)); };
        process.ErrorDataReceived += (_, e) => { if (e.Data != null) Dispatcher.BeginInvoke(() => AppendLog("ERROR: " + e.Data)); };
        try
        {
            AppendLog($"Starting {operationName}: {scriptName} {string.Join(" ", arguments)}");
            process.Start();
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            await process.WaitForExitAsync();
            AppendLog($"{operationName} finished with exit code {process.ExitCode}.");
            AppendCurrentState();
        }
        catch (Exception ex) { AppendLog("ERROR: " + ex); }
        finally
        {
            process.Dispose();
            activeProcess = null;
            criticalOperation = false;
            SetRunningState(false, false, "Ready");
        }
    }

    private void Stop_Click(object sender, RoutedEventArgs e)
    {
        if (!criticalOperation && activeProcess is { HasExited: false } process) try { process.Kill(true); } catch { }
    }

    private void SetRunningState(bool running, bool stoppable, string status)
    {
        ScanButton.IsEnabled = !running;
        UninstallButton.IsEnabled = !running;
        CleanupButton.IsEnabled = !running;
        StatusButton.IsEnabled = !running;
        DiagnoseButton.IsEnabled = !running;
        RecoveryButton.IsEnabled = !running;
        StopButton.IsEnabled = running && stoppable;
        Status.Text = status;
    }

    private void OnWindowClosing(object? sender, System.ComponentModel.CancelEventArgs e)
    {
        if (activeProcess is { HasExited: false } process)
        {
            var answer = MessageBox.Show(
                criticalOperation
                    ? "A protected full-uninstall preparation is running. Closing will stop the PowerShell wrapper. Close anyway?"
                    : "An operation is running. Stop it and close the app?",
                "Close Techloq Uninstaller",
                MessageBoxButton.YesNo,
                MessageBoxImage.Warning);
            if (answer != MessageBoxResult.Yes) { e.Cancel = true; return; }
            try { process.Kill(true); } catch { }
        }
    }

    private void AppendLog(string message)
    {
        Log.AppendText($"{DateTime.Now:HH:mm:ss}  {message}{Environment.NewLine}");
        Log.ScrollToEnd();
    }

    private void Copy_Click(object sender, RoutedEventArgs e) => Clipboard.SetText(Log.Text);
}
