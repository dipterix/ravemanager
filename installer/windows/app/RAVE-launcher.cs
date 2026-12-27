// RAVE-launcher.exe: RAVE's launcher in a window of its own, as RAVE.app has it on macOS
// (installer/windows/README.md, "The window"). Stage app of installer/windows/build.py compiles this
// file with the C# compiler that is a part of Windows, which knows nothing newer than C# 5.
//
// - It runs `bin\rave.exe launcher --no-browser --exit-on-restart` without a console window, and says
//   "Starting RAVE" until the launcher's page answers. Then it shows the page with WebView2, the web
//   view of Microsoft Edge. Other addresses, those of RAVE's sessions among them, open in the web
//   browser; so does the page itself on a computer without WebView2.
// - What the launcher prints goes into its log, with this program's own lines ("# RAVE-launcher").
// - Closing the window ends the launcher. While RAVE sessions run, it asks what to do with them.
// - A launcher that ends with status 75 wants to be started again. When it ends otherwise, the
//   window shows the end of what it printed.
// - When this program ends, however that comes, Windows ends the launcher too (class Launcher).
//   RAVE's sessions and jobs are outside of that (popen_apart() in the launcher's system.py).
// - A launcher that this account started elsewhere, such as in a terminal, is shown and left alone.
//
// Compiled with /define:TRIAL, for the tests, it writes the addresses for the web browser into opened.txt
// beside it instead, and forwards WEBVIEW2_BROWSER_EXECUTABLE_FOLDER to WebView2 (which an administrator's
// program otherwise ignores).

using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Management;
using System.Net.Sockets;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;

[assembly: AssemblyTitle("RAVE")]
[assembly: AssemblyProduct("RAVE")]
[assembly: TargetFramework(".NETFramework,Version=v4.8")]

static class Program
{
    public const string Title = "RAVE";  // of its windows
    // The folder of this program, which is the one RAVE is installed in
    public static readonly string Root = AppDomain.CurrentDomain.BaseDirectory;
    // The account's RAVE folder
    public static readonly string Files = Path.Combine(Environment.GetEnvironmentVariable("LOCALAPPDATA"), "RAVE");

    [STAThread]
    static void Main()
    {
        string name = @"Local\" + Application.ExecutablePath.Replace('\\', '/').ToLowerInvariant();
        // One that has closed its window needs a moment to end
        for (Stopwatch waited = Stopwatch.StartNew(); waited.Elapsed.TotalSeconds < 15; Thread.Sleep(200))
        {
            bool first;
            using (new Mutex(true, name, out first))
            {
                if (!first && ShowOther())
                    return;
                if (!first)
                    continue;
                CoreWebView2Environment.SetLoaderDllFolderPath(Path.Combine(Root, "ExternBin", "webview2"));
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new LauncherWindow());
                return;
            }
        }
    }

    // Brings the window that is open already to the front, or the question that it asks. Whether there is one.
    static bool ShowOther()
    {
        // Windows gives a program small windows of its own too, so its Process.MainWindowHandle would not do
        var programs = Process.GetProcessesByName(Process.GetCurrentProcess().ProcessName).Select(other => other.Id);
        IntPtr window = IntPtr.Zero;
        while ((window = Native.FindWindowEx(IntPtr.Zero, window, null, Title)) != IntPtr.Zero)
        {
            int program;
            Native.GetWindowThreadProcessId(window, out program);
            if (!programs.Contains(program) || !Native.IsWindowVisible(window))
                continue;
            if (Native.IsIconic(window))
                Native.ShowWindow(window, Native.SW_RESTORE);
            Native.SetForegroundWindow(Native.GetLastActivePopup(window));
            return true;
        }
        return false;
    }
}

sealed class LauncherWindow : Form
{
    static readonly string Rave = Path.Combine(Program.Root, "bin", "rave.exe");

    readonly Log log = new Log(Path.Combine(Program.Files, "Logs", "Launcher", "launcher.log"));
    readonly Label heading = new Label(), text = new Label();
    readonly TableLayoutPanel status = new TableLayoutPanel();
    WebView2 web;
    CoreWebView2Environment environment;  // the web view's
    Task webEnded;                      // the web view's own programs have ended; none without a web view
    Launcher launcher;
    TaskCompletionSource<string> lost;  // gets why the page can no longer be shown
    bool asking;                        // a question is open
    bool closing;                       // the window was closed: it asks what to do, or ends what runs
    bool ended;                         // nothing runs any more

    public LauncherWindow()
    {
        bool dark = 0.Equals(Registry.GetValue(
            @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1));
        SuspendLayout();
        AutoScaleDimensions = new SizeF(96, 96);
        AutoScaleMode = AutoScaleMode.Dpi;
        Text = Program.Title;
        Icon = new Icon(Assembly.GetExecutingAssembly().GetManifestResourceStream("rave-logo.ico"));
        BackColor = dark ? Color.FromArgb(32, 32, 32) : Color.White;
        ForeColor = dark ? Color.White : Color.Black;
        ClientSize = new Size(1100, 720);
        MinimumSize = new Size(900, 600);
        StartPosition = FormStartPosition.CenterScreen;

        heading.Font = new Font("Segoe UI", 15);
        text.Font = new Font("Segoe UI", 10);
        text.MaximumSize = new Size(560, 0);
        text.TextAlign = ContentAlignment.TopCenter;
        var progress = new ProgressBar { Style = ProgressBarStyle.Marquee, Size = new Size(240, 6) };
        status.Dock = DockStyle.Fill;
        status.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
        foreach (Control part in new Control[] { heading, text, progress })
        {
            part.Anchor = AnchorStyles.None;
            part.AutoSize = part is Label;
            part.Margin = new Padding(0, 0, 0, 16);
            status.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            status.Controls.Add(part, 0, status.RowStyles.Count - 1);
        }
        status.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
        status.RowCount = status.RowStyles.Count;
        Controls.Add(status);
        ResumeLayout(true);

        // No larger than the screen
        Size screen = Screen.FromPoint(Cursor.Position).WorkingArea.Size;
        MinimumSize = new Size(Math.Min(MinimumSize.Width, screen.Width), Math.Min(MinimumSize.Height, screen.Height));
        Size = new Size(Math.Min(Width, screen.Width), Math.Min(Height, screen.Height));
        int on = dark ? 1 : 0;
        Native.DwmSetWindowAttribute(Handle, Native.DWMWA_USE_IMMERSIVE_DARK_MODE, ref on, sizeof(int));
    }

    // ---- The launcher and its page --------------------------------------------------

    protected override async void OnShown(EventArgs e)
    {
        base.OnShown(e);
        ShowStatus("Starting RAVE",
                   "The RAVE launcher is starting. The first start after an install can take a minute.");
        while (true)
        {
            string problem = await RunLauncher();
            while (closing)
                await Task.Delay(200);
            if (problem == null)
            {
                ShowStatus("Starting RAVE again", "The RAVE launcher is starting again.");
                continue;
            }
            await AskWhatNext(problem);
            ShowStatus("Starting RAVE", "The RAVE launcher is starting.");
        }
    }

    // Runs the launcher and shows its page until it ends. Returns why it did, or nothing when it is to start again.
    async Task<string> RunLauncher()
    {
        lost = new TaskCompletionSource<string>();
        Task<string> view = OpenWebView();
        try
        {
            launcher = new Launcher(Rave, log, this);
        }
        catch (Win32Exception error)
        {
            return CannotRun(error);
        }
        for (Stopwatch waited = Stopwatch.StartNew(); !await launcher.Answers(); await Task.Delay(300))
        {
            if (launcher.Ended.IsCompleted && !launcher.FoundAnother)
                return "The RAVE launcher stopped before its page was ready (exit status " + launcher.Ended.Result + ").";
            if (waited.Elapsed.TotalSeconds < 180)
                continue;
            await launcher.Stop();
            return "The RAVE launcher did not start within 3 minutes.";
        }
        log.Note((launcher.FoundAnother ? "a launcher that ran already answers at " : "the launcher answers at ") +
                 launcher.Page);
        string noView = await view;
        while (closing)
            await Task.Delay(200);
        if (noView == null)
        {
            web.CoreWebView2.Navigate(launcher.Page.ToString());
        }
        else
        {
            log.Note("no web view: " + noView);
            OpenOutside(launcher.Page.ToString());
            ShowStatus("RAVE is open in your web browser", "Microsoft Edge WebView2 would show it in this window, but it " +
                       "does not work here: " + noView + "\n\nClosing this window ends the launcher.");
        }
        if (launcher.FoundAnother || await Task.WhenAny(launcher.Ended, lost.Task) == lost.Task)
        {
            string problem = await lost.Task;
            await launcher.Stop();
            return problem;
        }
        return launcher.Ended.Result == 75 ? null : "The RAVE launcher ended (exit status " + launcher.Ended.Result + ").";
    }

    // Makes the web view, behind the status. Returns why there is none, or nothing.
    async Task<string> OpenWebView()
    {
        if (web != null)
            web.Dispose();
        web = new WebView2 { Dock = DockStyle.Fill, DefaultBackgroundColor = BackColor };
        Controls.Add(web);
        try
        {
#if TRIAL
            string browser = Environment.GetEnvironmentVariable("WEBVIEW2_BROWSER_EXECUTABLE_FOLDER");
#else
            string browser = null;
#endif
            environment = await CoreWebView2Environment.CreateAsync(
                browser, Path.Combine(Program.Files, "UserPreferences", "RAVE-launcher"));
            var exited = new TaskCompletionSource<bool>();
            environment.BrowserProcessExited += (sender, e) => exited.TrySetResult(true);
            await web.EnsureCoreWebView2Async(environment);
            webEnded = exited.Task;
        }
        catch (Exception error)
        {
            // Its kind, its code and the calls that it came from, in one line
            log.Note("the web view could not be made: " + error.ToString().Replace("\r\n", " | "));
            return error.Message;
        }
        CoreWebView2 core = web.CoreWebView2;
        core.NavigationStarting += (sender, e) =>
        {
            Uri address;
            if (Uri.TryCreate(e.Uri, UriKind.Absolute, out address) &&
                Uri.Compare(address, launcher.Page, UriComponents.SchemeAndServer, UriFormat.Unescaped,
                            StringComparison.OrdinalIgnoreCase) == 0)
                return;
            e.Cancel = true;
            OpenOutside(e.Uri);
        };
        core.NewWindowRequested += (sender, e) =>
        {
            e.Handled = true;
            OpenOutside(e.Uri);
        };
        core.DOMContentLoaded += (sender, e) =>
        {
            if (closing || launcher.Ended.IsCompleted && !launcher.FoundAnother)
                return;
            if (status.Visible)
                log.Note("the window shows " + core.Source);
            status.Visible = false;
            web.Focus();
        };
        core.NavigationCompleted += async (sender, e) =>
        {
            // The end of a launcher that this window started shows without this. A download is no success either.
            if (!e.IsSuccess && launcher.FoundAnother && !await launcher.Answers())
                lost.TrySetResult("The RAVE launcher at " + launcher.Page + " does not answer any more.");
        };
        core.ProcessFailed += (sender, e) =>
        {
            log.Note("the web view failed: " + e.ProcessFailedKind);
            if (e.ProcessFailedKind == CoreWebView2ProcessFailedKind.BrowserProcessExited)
                lost.TrySetResult("Microsoft Edge WebView2, which shows the launcher's page, ended.");
            else if (e.ProcessFailedKind == CoreWebView2ProcessFailedKind.RenderProcessExited)
                web.Reload();
        };
        return null;
    }

    // Opens a page or a mail address with the program that the account has for it
    void OpenOutside(string address)
    {
        Uri parsed;
        if (!Uri.TryCreate(address, UriKind.Absolute, out parsed) ||
            !new[] { Uri.UriSchemeHttp, Uri.UriSchemeHttps, Uri.UriSchemeMailto }.Contains(parsed.Scheme))
            return;
#if TRIAL
        System.IO.File.AppendAllText(Path.Combine(Program.Root, "opened.txt"), parsed.AbsoluteUri + "\n");
#else
        try
        {
            Process.Start(parsed.AbsoluteUri);
        }
        catch (Win32Exception error)
        {
            log.Note("cannot open " + parsed.AbsoluteUri + ": " + error.Message);
        }
#endif
    }

    static string CannotRun(Win32Exception error)
    {
        return "Cannot run " + Rave + ": " + error.Message;
    }

    // ---- What the window says -------------------------------------------------------

    // Shows a text in place of the page
    void ShowStatus(string title, string more)
    {
        heading.Text = title;
        text.Text = more;
        status.Visible = true;
        status.BringToFront();
    }

    // The launcher does not run. Returns when it is to be started again.
    async Task AskWhatNext(string problem)
    {
        log.Note(problem);
        while (true)
        {
            int answer = Ask("The RAVE launcher does not run",
                             problem + "\n\nThe end of its log (" + log.File + "):", log.End,
                             "Try Again", "Start RAVE without the launcher", "Quit");
            if (answer == 0)
                return;
            if (answer == 1)
                try
                {
                    // In a console window, where it says what it does. Closing that ends it.
                    Process.Start(new ProcessStartInfo(Rave, "start") { WorkingDirectory = Command.Home });
                    closing = true;
                    End();
                }
                catch (Win32Exception error)
                {
                    problem = CannotRun(error);
                    continue;
                }
            Close();
            // Goes on when the account cancels that, because of its sessions
            while (closing)
                await Task.Delay(200);
        }
    }

    // Asks a question. Returns the number of the answer; closing the question gives the last one.
    int Ask(string question, string more, string details, params string[] answers)
    {
        int answer = answers.Length - 1;
        using (var dialog = new Form())
        {
            dialog.SuspendLayout();
            dialog.AutoScaleDimensions = new SizeF(96, 96);
            dialog.AutoScaleMode = AutoScaleMode.Dpi;
            dialog.Text = Text;
            dialog.Font = new Font("Segoe UI", 9);
            dialog.FormBorderStyle = FormBorderStyle.FixedDialog;
            dialog.MaximizeBox = dialog.MinimizeBox = dialog.ShowIcon = dialog.ShowInTaskbar = false;
            dialog.StartPosition = FormStartPosition.CenterParent;
            dialog.AutoSize = true;
            dialog.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            dialog.Padding = new Padding(16);
            var rows = new FlowLayoutPanel
            {
                FlowDirection = FlowDirection.TopDown, WrapContents = false, Dock = DockStyle.Fill,
                AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink
            };
            var width = new Size(620, 0);
            rows.Controls.Add(new Label
            {
                Text = question, Font = new Font("Segoe UI", 12), AutoSize = true, MaximumSize = width,
                Margin = new Padding(0, 0, 0, 8)
            });
            rows.Controls.Add(new Label
            {
                Text = more, AutoSize = true, MaximumSize = width, Margin = new Padding(0, 0, 0, 12)
            });
            if (details != null)
            {
                var box = new TextBox
                {
                    Text = details, Multiline = true, ReadOnly = true, WordWrap = false, ScrollBars = ScrollBars.Both,
                    Font = new Font("Consolas", 9), Size = new Size(620, 220), Margin = new Padding(0, 0, 0, 12),
                    TabStop = false
                };
                rows.Controls.Add(box);
                dialog.Shown += (sender, e) =>
                {
                    box.SelectionStart = details.LastIndexOf('\n') + 1;  // the start of the last line
                    box.ScrollToCaret();
                };
            }
            var buttons = new FlowLayoutPanel
            {
                AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Anchor = AnchorStyles.Right,
                Margin = new Padding(0)
            };
            for (int i = 0; i < answers.Length; i++)
            {
                int number = i;
                var button = new Button
                {
                    Text = answers[i], AutoSize = true, MinimumSize = new Size(90, 28), Margin = new Padding(8, 0, 0, 0)
                };
                button.Click += (sender, e) =>
                {
                    answer = number;
                    dialog.Close();
                };
                buttons.Controls.Add(button);
            }
            dialog.AcceptButton = (Button)buttons.Controls[0];
            dialog.CancelButton = (Button)buttons.Controls[answers.Length - 1];
            rows.Controls.Add(buttons);
            dialog.Controls.Add(rows);
            dialog.ResumeLayout(true);
            asking = true;
            dialog.ShowDialog(this);
            asking = false;
        }
        return answer;
    }

    // ---- The end --------------------------------------------------------------------

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        base.OnFormClosing(e);
        // When the account signs out, Windows ends RAVE's sessions as well
        if (ended || e.CloseReason == CloseReason.WindowsShutDown)
            return;
        e.Cancel = true;
        if (!closing && !asking)
            ShutDown();
    }

    async void ShutDown()
    {
        closing = true;
        int sessions = await CountPrograms("rave-pkg-start:");
        bool stop = false;
        if (sessions > 0)
        {
            int answer = Ask(sessions == 1 ? "A RAVE session is running." : sessions + " RAVE sessions are running.",
                             "Shut down RAVE stops the sessions and the launcher. If you keep the sessions running, go on " +
                             "using them in your web browser, and open RAVE again to see or stop them.", null,
                             "Shut down RAVE", "Keep the sessions running", "Cancel");
            if (answer == 2)
            {
                closing = false;
                return;
            }
            stop = answer == 0;
        }
        const string Title = "Shutting down RAVE";
        ShowStatus(Title, "");
        log.Note("shutting down" + (stop ? ", sessions included" : ""));
        while (await CountPrograms("rave-pkg-change:") > 0)
        {
            ShowStatus(Title, "Waiting for an install or update of RAVE to finish.");
            await Task.Delay(2000);
        }
        if (stop)
        {
            ShowStatus(Title, "Stopping the RAVE sessions.");
            await Task.WhenAny(new Command(Rave, "session stop --all", log, this).Ended, Task.Delay(120000));
            int left = await CountPrograms("rave-pkg-start:");
            if (left > 0)
                Ask(left == 1 ? "A RAVE session could not be stopped." : left + " RAVE sessions could not be stopped.",
                    (left == 1 ? "It goes" : "They go") + " on without this window.\n\nThe end of the launcher's log (" +
                    log.File + "):", log.End, "OK");
        }
        ShowStatus(Title, "Stopping the launcher.");
        if (launcher != null)
            await launcher.Stop();
        log.Note("shut down");
        End();
    }

    // Ends this program after the web view's own programs, which use the account's RAVE folder until they end
    async void End()
    {
        Hide();
        if (webEnded != null)
        {
            web.Dispose();
            await Task.WhenAny(webEnded, Task.Delay(5000));
        }
        ended = true;
        Close();
    }

    // How many programs of this RAVE have a mark on their command line. `rave` puts one on R's when it starts a
    // session, and when it changes RAVE's packages. R runs as two programs, one below the other: they count as one.
    Task<int> CountPrograms(string mark)
    {
        return Task.Run(() =>
        {
            string own = "\"" + Program.Root.Replace('\\', '/');
            var parents = new Dictionary<uint, uint>();
            try
            {
                using (var search = new ManagementObjectSearcher("SELECT ProcessId, ParentProcessId, CommandLine " +
                                                                 "FROM Win32_Process WHERE CommandLine LIKE '%" + mark + "%'"))
                    foreach (ManagementBaseObject found in search.Get())
                        if (((string)found["CommandLine"]).IndexOf(own, StringComparison.OrdinalIgnoreCase) >= 0)
                            parents[(uint)found["ProcessId"]] = (uint)found["ParentProcessId"];
            }
            catch (Exception error)
            {
                log.Note("cannot ask Windows for RAVE's programs: " + error.Message);
            }
            return parents.Values.Count(parent => !parents.ContainsKey(parent));
        });
    }
}

// The launcher's log, a file that holds earlier starts too
sealed class Log
{
    public readonly string File;
    readonly StreamWriter writer;
    readonly Queue<string> last = new Queue<string>();

    public Log(string file)
    {
        File = file;
        Directory.CreateDirectory(Path.GetDirectoryName(file));
        var earlier = new FileInfo(file);
        if (earlier.Exists && earlier.Length > 1 << 20)
        {
            System.IO.File.Delete(file + ".1");
            earlier.MoveTo(file + ".1");
        }
        writer = new StreamWriter(new FileStream(file, FileMode.Append, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete),
                                  new UTF8Encoding(false)) { AutoFlush = true };
    }

    // The last lines since this program started
    public string End
    {
        get
        {
            lock (last)
                return string.Join("\r\n", last);
        }
    }

    public void Write(string line)
    {
        lock (last)
        {
            writer.WriteLine(line);
            last.Enqueue(line);
            if (last.Count > 40)
                last.Dequeue();
        }
    }

    public void Note(string line)
    {
        Write("# RAVE-launcher " + DateTime.Now.ToString("yyyy-MM-dd'T'HH:mm:sszzz") + ": " + line);
    }
}

// A `rave` command, run without a console window. What it prints goes into the log.
class Command
{
    public static readonly string Home = Environment.GetEnvironmentVariable("USERPROFILE");
    protected readonly Process Process = new Process();
    protected readonly Log Log;
    readonly TaskCompletionSource<int> ended = new TaskCompletionSource<int>();

    // Its exit status, once it has ended
    public Task<int> Ended { get { return ended.Task; } }

    // `window` is in the thread that everything here happens in
    public Command(string rave, string words, Log log, ISynchronizeInvoke window)
    {
        Log = log;
        Process.StartInfo = new ProcessStartInfo(rave, words)
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Home,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
        };
        int open = 2;
        DataReceivedEventHandler received = (sender, e) =>
        {
            if (e.Data == null)
                open--;
            else
                Said(e.Data);
        };
        Process.OutputDataReceived += received;
        Process.ErrorDataReceived += received;
        Process.Exited += async (sender, e) =>
        {
            // What it printed last may still be on its way
            for (int i = 0; i < 10 && open > 0; i++)
                await Task.Delay(100);
            ended.TrySetResult(Process.ExitCode);
        };
        Process.EnableRaisingEvents = true;
        Process.SynchronizingObject = window;
        // Lets it get Ctrl+C (Launcher.Stop()), also when this program was started without that
        Native.SetConsoleCtrlHandler(null, false);
        Process.Start();
        Process.StandardInput.Close();
        Process.BeginOutputReadLine();
        Process.BeginErrorReadLine();
    }

    protected virtual void Said(string line)
    {
        Log.Write(line);
    }
}

// `rave launcher`. It is in a job object that this program alone holds, so Windows ends it with this program.
sealed class Launcher : Command
{
    readonly SafeFileHandle job = Native.CreateJobObject(IntPtr.Zero, null);
    bool another;

    // Its page, once it has printed the address
    public Uri Page { get; private set; }
    // The page is that of a launcher of this account that ran already
    public bool FoundAnother { get; private set; }

    public Launcher(string rave, Log log, ISynchronizeInvoke window)
        : base(rave, "launcher --no-browser --exit-on-restart", log, window)
    {
        var limits = new Native.JobLimits
        {
            LimitFlags = Native.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | Native.JOB_OBJECT_LIMIT_BREAKAWAY_OK
        };
        Native.SetInformationJobObject(job, Native.JobObjectExtendedLimitInformation, ref limits, Marshal.SizeOf(limits));
        Native.AssignProcessToJobObject(job, Process.Handle);
    }

    // Reads the lines of runlauncher.py in the launcher (inst/launcher2/launcher/management/commands)
    protected override void Said(string line)
    {
        base.Said(line);
        another |= line.StartsWith("A launcher runs already");
        Uri page;
        if (line.StartsWith("URL: ") && Uri.TryCreate(line.Substring(5), UriKind.Absolute, out page) &&
            page.Scheme.StartsWith("http") && page.IsLoopback)
        {
            Page = page;
            FoundAnother = another;
        }
    }

    // Whether its page can be opened now
    public async Task<bool> Answers()
    {
        if (Page == null)
            return false;
        bool six = Page.HostNameType == UriHostNameType.IPv6;
        using (var client = new TcpClient(six ? AddressFamily.InterNetworkV6 : AddressFamily.InterNetwork))
            try
            {
                await client.ConnectAsync(Page.DnsSafeHost, Page.Port);
                return true;
            }
            catch (SocketException)
            {
                return false;
            }
    }

    // Ends it, and waits for that. It gets Ctrl+C, as in a terminal, and leaves everything in order.
    public async Task Stop()
    {
        if (!Ended.IsCompleted && Native.AttachConsole(Process.Id))
        {
            // This program is in the launcher's console now, and gets Ctrl+C too
            Native.SetConsoleCtrlHandler(Native.GoOn, true);
            Native.GenerateConsoleCtrlEvent(Native.CTRL_C_EVENT, 0);
            if (await Task.WhenAny(Ended, Task.Delay(10000)) != Ended)
                Log.Note("the launcher did not stop within 10 s: Windows ends it");
            Native.FreeConsole();
        }
        job.Dispose();
        await Ended;
    }
}

static class Native
{
    public const int SW_RESTORE = 9;
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string kind, string title);
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr window, out int process);
    [DllImport("user32.dll")]
    public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")]
    public static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr window, int how);
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")]
    public static extern IntPtr GetLastActivePopup(IntPtr window);

    public const int DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
    [DllImport("dwmapi.dll")]
    public static extern int DwmSetWindowAttribute(IntPtr window, int name, ref int value, int size);

    public delegate bool ControlHandler(uint signal);
    public static readonly ControlHandler GoOn = signal => true;
    public const uint CTRL_C_EVENT = 0;
    [DllImport("kernel32.dll")]
    public static extern bool AttachConsole(int process);
    [DllImport("kernel32.dll")]
    public static extern bool FreeConsole();
    [DllImport("kernel32.dll")]
    public static extern bool SetConsoleCtrlHandler(ControlHandler handler, bool add);
    [DllImport("kernel32.dll")]
    public static extern bool GenerateConsoleCtrlEvent(uint signal, uint group);

    [StructLayout(LayoutKind.Sequential)]
    public struct JobLimits  // JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass, SchedulingClass;
        public ulong ReadOperations, WriteOperations, OtherOperations, ReadBytes, WrittenBytes, OtherBytes;
        public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
    }

    public const uint JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE = 0x2000, JOB_OBJECT_LIMIT_BREAKAWAY_OK = 0x0800;
    public const int JobObjectExtendedLimitInformation = 9;
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    public static extern SafeFileHandle CreateJobObject(IntPtr security, string name);
    [DllImport("kernel32.dll")]
    public static extern bool SetInformationJobObject(SafeFileHandle job, int kind, ref JobLimits limits, int size);
    [DllImport("kernel32.dll")]
    public static extern bool AssignProcessToJobObject(SafeFileHandle job, IntPtr process);
}
