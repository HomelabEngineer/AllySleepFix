// Ally Sleep Fix - game suspend/resume helper
//
// Runs hidden in the user's session. When the device starts going to sleep
// (display turns off for Modern Standby, or PBT_APMSUSPEND for S3/hibernate)
// it freezes the foreground fullscreen game with NtSuspendProcess. When the
// device wakes it waits a moment for the GPU/display/controllers to settle and
// then unfreezes the game. This is the same idea Winhanced / Nyrna use so a
// game does not keep running (and draining battery, or desyncing its timers)
// while Windows thinks the device is asleep.
//
// Command line:
//   (none)             run the helper
//   --exit             ask a running helper to resume everything and exit
//   --resume-orphans   resume any processes left frozen by a helper that died

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

[assembly: System.Reflection.AssemblyTitle("Ally Sleep Fix Helper")]
[assembly: System.Reflection.AssemblyProduct("Ally Sleep Fix")]
[assembly: System.Reflection.AssemblyVersion("1.0.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("1.0.0.0")]

namespace AllySleepFix
{
    static class Native
    {
        public const int WM_POWERBROADCAST = 0x0218;
        public const int WM_QUERYENDSESSION = 0x0011;
        public const int WM_ENDSESSION = 0x0016;
        public const int PBT_APMSUSPEND = 0x0004;
        public const int PBT_APMRESUMESUSPEND = 0x0007;
        public const int PBT_APMRESUMEAUTOMATIC = 0x0012;
        public const int PBT_POWERSETTINGCHANGE = 0x8013;

        public const uint PROCESS_SUSPEND_RESUME = 0x0800;
        public const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
        public const uint TH32CS_SNAPPROCESS = 0x00000002;
        public const uint MONITOR_DEFAULTTONEAREST = 2;

        public static Guid GUID_CONSOLE_DISPLAY_STATE = new Guid("6fe69556-704a-47a0-8f24-c28d936fda47");

        [StructLayout(LayoutKind.Sequential)]
        public struct RECT { public int Left, Top, Right, Bottom; }

        [StructLayout(LayoutKind.Sequential)]
        public struct MONITORINFO
        {
            public int cbSize;
            public RECT rcMonitor;
            public RECT rcWork;
            public uint dwFlags;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        public struct PROCESSENTRY32
        {
            public uint dwSize;
            public uint cntUsage;
            public uint th32ProcessID;
            public IntPtr th32DefaultHeapID;
            public uint th32ModuleID;
            public uint cntThreads;
            public uint th32ParentProcessID;
            public int pcPriClassBase;
            public uint dwFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
            public string szExeFile;
        }

        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
        [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr hWnd, uint flags);
        [DllImport("user32.dll")] public static extern bool GetMonitorInfo(IntPtr hMonitor, ref MONITORINFO mi);
        [DllImport("user32.dll")] public static extern IntPtr RegisterPowerSettingNotification(IntPtr hRecipient, ref Guid powerSettingGuid, int flags);
        [DllImport("user32.dll")] public static extern bool UnregisterPowerSettingNotification(IntPtr handle);
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
        [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr value);

        [DllImport("kernel32.dll", SetLastError = true)] public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
        [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool QueryFullProcessImageName(IntPtr h, int flags, StringBuilder name, ref int size);
        [DllImport("kernel32.dll")] public static extern bool GetProcessTimes(IntPtr h, out long creation, out long exit, out long kernel, out long user);
        [DllImport("kernel32.dll", SetLastError = true)] public static extern IntPtr CreateToolhelp32Snapshot(uint flags, uint pid);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32FirstW")] public static extern bool Process32First(IntPtr snap, ref PROCESSENTRY32 pe);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "Process32NextW")] public static extern bool Process32Next(IntPtr snap, ref PROCESSENTRY32 pe);
        [DllImport("kernel32.dll")] public static extern bool ProcessIdToSessionId(uint pid, out uint session);

        [DllImport("ntdll.dll")] public static extern int NtSuspendProcess(IntPtr h);
        [DllImport("ntdll.dll")] public static extern int NtResumeProcess(IntPtr h);
    }

    class Config
    {
        public bool SuspendGames = true;
        public int ResumeDelayMs = 1500;
        public bool RequireFullscreen = true;
        public bool SuspendChildProcesses = true;
        public bool SuspendOnDisplayOff = true;
        public int RecentGameSeconds = 20;
        public List<Regex> Exclude = new List<Regex>();

        public static readonly string[] DefaultExclude = new string[] {
            "explorer.exe", "dwm.exe", "ApplicationFrameHost.exe", "ShellExperienceHost.exe",
            "StartMenuExperienceHost.exe", "SearchHost.exe", "TextInputHost.exe", "LockApp.exe",
            "Playnite.FullscreenApp.exe", "Playnite.DesktopApp.exe", "AnyFSE*.exe",
            "XboxPcApp*.exe", "GameBar*.exe", "ArmouryCrate*.exe", "ArmourySocketServer.exe",
            "steam.exe", "steamwebhelper.exe", "antimicrox.exe", "AllySleepHelper.exe"
        };

        static Regex Wildcard(string pattern)
        {
            string rx = "^" + Regex.Escape(pattern.Trim()).Replace("\\*", ".*").Replace("\\?", ".") + "$";
            return new Regex(rx, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
        }

        public bool IsExcluded(string exeName)
        {
            foreach (Regex r in Exclude) if (r.IsMatch(exeName)) return true;
            return false;
        }

        static bool ParseBool(string v, bool def)
        {
            v = v.Trim().ToLowerInvariant();
            if (v == "true" || v == "1" || v == "yes" || v == "on") return true;
            if (v == "false" || v == "0" || v == "no" || v == "off") return false;
            return def;
        }

        public static Config Load(string path)
        {
            Config c = new Config();
            bool excludeSet = false;
            try
            {
                if (File.Exists(path))
                {
                    foreach (string raw in File.ReadAllLines(path))
                    {
                        string line = raw.Trim();
                        if (line.Length == 0 || line.StartsWith(";") || line.StartsWith("#") || line.StartsWith("[")) continue;
                        int eq = line.IndexOf('=');
                        if (eq <= 0) continue;
                        string key = line.Substring(0, eq).Trim().ToLowerInvariant();
                        string val = line.Substring(eq + 1).Trim();
                        int n;
                        switch (key)
                        {
                            case "suspendgames": c.SuspendGames = ParseBool(val, c.SuspendGames); break;
                            case "requirefullscreen": c.RequireFullscreen = ParseBool(val, c.RequireFullscreen); break;
                            case "suspendchildprocesses": c.SuspendChildProcesses = ParseBool(val, c.SuspendChildProcesses); break;
                            case "suspendondisplayoff": c.SuspendOnDisplayOff = ParseBool(val, c.SuspendOnDisplayOff); break;
                            case "resumedelayms": if (int.TryParse(val, out n) && n >= 0 && n <= 30000) c.ResumeDelayMs = n; break;
                            case "recentgameseconds": if (int.TryParse(val, out n) && n >= 0 && n <= 600) c.RecentGameSeconds = n; break;
                            case "exclude":
                                excludeSet = true;
                                foreach (string p in val.Split(','))
                                    if (p.Trim().Length > 0) c.Exclude.Add(Wildcard(p));
                                break;
                        }
                    }
                }
            }
            catch { }
            if (!excludeSet)
                foreach (string p in DefaultExclude) c.Exclude.Add(Wildcard(p));
            // Never freeze ourselves, whatever the config says.
            c.Exclude.Add(Wildcard("AllySleepHelper.exe"));
            return c;
        }
    }

    class Frozen
    {
        public uint Pid;
        public long Created;
        public string Name;
    }

    static class Proc
    {
        public static string ImagePath(uint pid)
        {
            IntPtr h = Native.OpenProcess(Native.PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
            if (h == IntPtr.Zero) return null;
            try
            {
                StringBuilder sb = new StringBuilder(1024);
                int size = sb.Capacity;
                return Native.QueryFullProcessImageName(h, 0, sb, ref size) ? sb.ToString() : null;
            }
            finally { Native.CloseHandle(h); }
        }

        public static long CreationTime(uint pid)
        {
            IntPtr h = Native.OpenProcess(Native.PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
            if (h == IntPtr.Zero) return 0;
            try
            {
                long c, e, k, u;
                return Native.GetProcessTimes(h, out c, out e, out k, out u) ? c : 0;
            }
            finally { Native.CloseHandle(h); }
        }

        public static bool Suspend(uint pid)
        {
            IntPtr h = Native.OpenProcess(Native.PROCESS_SUSPEND_RESUME, false, pid);
            if (h == IntPtr.Zero) return false;
            try { return Native.NtSuspendProcess(h) >= 0; }
            finally { Native.CloseHandle(h); }
        }

        public static bool Resume(uint pid)
        {
            IntPtr h = Native.OpenProcess(Native.PROCESS_SUSPEND_RESUME, false, pid);
            if (h == IntPtr.Zero) return false;
            try { return Native.NtResumeProcess(h) >= 0; }
            finally { Native.CloseHandle(h); }
        }

        // All descendants of root (children, grandchildren, ...).
        public static List<uint> Descendants(uint root)
        {
            Dictionary<uint, List<uint>> children = new Dictionary<uint, List<uint>>();
            IntPtr snap = Native.CreateToolhelp32Snapshot(Native.TH32CS_SNAPPROCESS, 0);
            List<uint> result = new List<uint>();
            if (snap == IntPtr.Zero || snap == new IntPtr(-1)) return result;
            try
            {
                Native.PROCESSENTRY32 pe = new Native.PROCESSENTRY32();
                pe.dwSize = (uint)Marshal.SizeOf(typeof(Native.PROCESSENTRY32));
                if (Native.Process32First(snap, ref pe))
                {
                    do
                    {
                        if (pe.th32ProcessID == pe.th32ParentProcessID) continue;
                        List<uint> list;
                        if (!children.TryGetValue(pe.th32ParentProcessID, out list))
                        {
                            list = new List<uint>();
                            children[pe.th32ParentProcessID] = list;
                        }
                        list.Add(pe.th32ProcessID);
                    } while (Native.Process32Next(snap, ref pe));
                }
            }
            finally { Native.CloseHandle(snap); }

            // Breadth-first walk. A child must have been created after its parent,
            // which protects against PID reuse making an unrelated process look like a child.
            Queue<uint> q = new Queue<uint>();
            HashSet<uint> seen = new HashSet<uint>();
            q.Enqueue(root);
            seen.Add(root);
            while (q.Count > 0)
            {
                uint p = q.Dequeue();
                List<uint> kids;
                if (!children.TryGetValue(p, out kids)) continue;
                long pc = CreationTime(p);
                foreach (uint k in kids)
                {
                    if (seen.Contains(k)) continue;
                    long kc = CreationTime(k);
                    if (pc != 0 && kc != 0 && kc < pc) continue;
                    seen.Add(k);
                    result.Add(k);
                    q.Enqueue(k);
                }
            }
            return result;
        }
    }

    class PowerWindow : NativeWindow
    {
        public delegate void Handler(ref Message m);
        readonly Handler handler;

        public PowerWindow(Handler h)
        {
            handler = h;
            CreateParams cp = new CreateParams();
            cp.Caption = "AllySleepFixHelper";
            cp.Style = 0;              // top-level, never shown (needed to receive broadcasts)
            cp.ExStyle = 0x00000080;   // WS_EX_TOOLWINDOW: keep out of Alt+Tab
            CreateHandle(cp);
        }

        protected override void WndProc(ref Message m)
        {
            handler(ref m);
            base.WndProc(ref m);
        }
    }

    class Helper : ApplicationContext
    {
        static readonly string DataDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "AllySleepFix");
        static readonly string ConfigPath = Path.Combine(DataDir, "config.ini");
        static readonly string LogPath = Path.Combine(DataDir, "helper.log");
        const string ExitEventName = "Local\\AllySleepFix_Exit";

        Config cfg;
        PowerWindow window;
        IntPtr displayNotify = IntPtr.Zero;
        readonly List<Frozen> frozen = new List<Frozen>();
        readonly System.Windows.Forms.Timer poll = new System.Windows.Forms.Timer();
        readonly System.Windows.Forms.Timer resumeTimer = new System.Windows.Forms.Timer();
        readonly EventWaitHandle exitEvent;
        readonly string statePath;

        uint lastGamePid;
        long lastGameCreated;
        string lastGameName;
        DateTime lastGameSeen = DateTime.MinValue;

        public Helper(EventWaitHandle exitEvt)
        {
            exitEvent = exitEvt;
            uint session;
            Native.ProcessIdToSessionId((uint)Process.GetCurrentProcess().Id, out session);
            statePath = Path.Combine(DataDir, "suspended-" + session + ".txt");

            try { Directory.CreateDirectory(DataDir); } catch { }
            cfg = Config.Load(ConfigPath);
            Log("Helper started (session " + session + ").");

            // Recover from a previous crash in this session.
            ResumeOrphans(statePath, true);

            window = new PowerWindow(OnMessage);
            Guid g = Native.GUID_CONSOLE_DISPLAY_STATE;
            displayNotify = Native.RegisterPowerSettingNotification(window.Handle, ref g, 0);

            poll.Interval = 1000;
            poll.Tick += delegate { Poll(); };
            poll.Start();

            resumeTimer.Tick += delegate { resumeTimer.Stop(); ResumeAll("wake"); };
        }

        void OnMessage(ref Message m)
        {
            try
            {
                if (m.Msg == Native.WM_POWERBROADCAST)
                {
                    int evt = m.WParam.ToInt32();
                    if (evt == Native.PBT_APMSUSPEND)
                        Freeze("system suspend");
                    else if (evt == Native.PBT_APMRESUMEAUTOMATIC || evt == Native.PBT_APMRESUMESUSPEND)
                        ScheduleResume("system resume");
                    else if (evt == Native.PBT_POWERSETTINGCHANGE && m.LParam != IntPtr.Zero)
                    {
                        Guid g = (Guid)Marshal.PtrToStructure(m.LParam, typeof(Guid));
                        if (g == Native.GUID_CONSOLE_DISPLAY_STATE)
                        {
                            int state = Marshal.ReadInt32(m.LParam, 20); // 0 off, 1 on, 2 dimmed
                            if (state == 0 && cfg.SuspendOnDisplayOff) Freeze("display off");
                            else if (state == 1) ScheduleResume("display on");
                        }
                    }
                    m.Result = new IntPtr(1);
                }
                else if (m.Msg == Native.WM_QUERYENDSESSION || m.Msg == Native.WM_ENDSESSION)
                {
                    ResumeAll("session ending");
                }
            }
            catch (Exception ex) { Log("Error: " + ex.Message); }
        }

        void Poll()
        {
            if (exitEvent.WaitOne(0))
            {
                Log("Exit requested.");
                ExitThread();
                return;
            }
            // Remember the last game the user had in front of them, in case an
            // overlay (Game Bar, Command Center) is in front at the moment of sleep.
            if (frozen.Count == 0)
            {
                uint pid; string name;
                if (ForegroundGame(out pid, out name))
                {
                    lastGamePid = pid;
                    lastGameName = name;
                    lastGameCreated = Proc.CreationTime(pid);
                    lastGameSeen = DateTime.UtcNow;
                }
            }
        }

        bool ForegroundGame(out uint pid, out string name)
        {
            pid = 0; name = null;
            IntPtr hwnd = Native.GetForegroundWindow();
            if (hwnd == IntPtr.Zero) return false;
            uint p;
            Native.GetWindowThreadProcessId(hwnd, out p);
            if (p <= 4 || p == (uint)Process.GetCurrentProcess().Id) return false;
            string path = Proc.ImagePath(p);
            if (string.IsNullOrEmpty(path)) return false;
            string win = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            if (path.StartsWith(win + "\\", StringComparison.OrdinalIgnoreCase)) return false;
            string exe = Path.GetFileName(path);
            if (cfg.IsExcluded(exe)) return false;
            if (cfg.RequireFullscreen && !IsFullscreen(hwnd)) return false;
            pid = p; name = exe;
            return true;
        }

        static bool IsFullscreen(IntPtr hwnd)
        {
            Native.RECT r;
            if (!Native.GetWindowRect(hwnd, out r)) return false;
            IntPtr mon = Native.MonitorFromWindow(hwnd, Native.MONITOR_DEFAULTTONEAREST);
            Native.MONITORINFO mi = new Native.MONITORINFO();
            mi.cbSize = Marshal.SizeOf(typeof(Native.MONITORINFO));
            if (!Native.GetMonitorInfo(mon, ref mi)) return false;
            return r.Left <= mi.rcMonitor.Left && r.Top <= mi.rcMonitor.Top &&
                   r.Right >= mi.rcMonitor.Right && r.Bottom >= mi.rcMonitor.Bottom;
        }

        void Freeze(string reason)
        {
            resumeTimer.Stop();
            cfg = Config.Load(ConfigPath);
            if (!cfg.SuspendGames) return;
            if (frozen.Count > 0) return; // already frozen for this sleep

            uint pid; string name;
            if (!ForegroundGame(out pid, out name))
            {
                bool recent = lastGamePid != 0 &&
                              (DateTime.UtcNow - lastGameSeen).TotalSeconds <= cfg.RecentGameSeconds &&
                              Proc.CreationTime(lastGamePid) == lastGameCreated && lastGameCreated != 0;
                if (!recent)
                {
                    Log("Sleep (" + reason + "): no game in the foreground, nothing to freeze.");
                    return;
                }
                pid = lastGamePid; name = lastGameName;
            }

            List<uint> targets = new List<uint>();
            targets.Add(pid);
            if (cfg.SuspendChildProcesses) targets.AddRange(Proc.Descendants(pid));

            foreach (uint t in targets)
            {
                string path = Proc.ImagePath(t);
                string exe = path == null ? "?" : Path.GetFileName(path);
                if (t != pid && path != null && cfg.IsExcluded(exe)) continue;
                long created = Proc.CreationTime(t);
                if (Proc.Suspend(t))
                {
                    frozen.Add(new Frozen { Pid = t, Created = created, Name = exe });
                }
                else if (t == pid)
                {
                    Log("Sleep (" + reason + "): could not freeze " + exe + " (protected or anti-cheat?).");
                }
            }
            if (frozen.Count > 0)
            {
                Log("Sleep (" + reason + "): froze " + name + " (pid " + pid + ")" +
                    (frozen.Count > 1 ? " and " + (frozen.Count - 1) + " child process(es)" : "") + ".");
                SaveState();
            }
        }

        void ScheduleResume(string reason)
        {
            if (frozen.Count == 0) return;
            Log("Wake (" + reason + "): resuming in " + cfg.ResumeDelayMs + " ms.");
            resumeTimer.Stop();
            if (cfg.ResumeDelayMs <= 0) { ResumeAll(reason); return; }
            resumeTimer.Interval = cfg.ResumeDelayMs;
            resumeTimer.Start();
        }

        void ResumeAll(string reason)
        {
            if (frozen.Count == 0) return;
            int ok = 0;
            // Children first, game process last, so helpers are ready when the game wakes.
            for (int i = frozen.Count - 1; i >= 0; i--)
            {
                Frozen f = frozen[i];
                if (Proc.CreationTime(f.Pid) == f.Created && Proc.Resume(f.Pid)) ok++;
            }
            Log("Resumed " + ok + " of " + frozen.Count + " process(es) (" + reason + ").");
            frozen.Clear();
            SaveState();
            lastGameSeen = DateTime.UtcNow;
        }

        void SaveState()
        {
            try
            {
                if (frozen.Count == 0)
                {
                    if (File.Exists(statePath)) File.Delete(statePath);
                    return;
                }
                List<string> lines = new List<string>();
                foreach (Frozen f in frozen) lines.Add(f.Pid + "|" + f.Created + "|" + f.Name);
                File.WriteAllLines(statePath, lines.ToArray());
            }
            catch { }
        }

        public static int ResumeOrphans(string path, bool log)
        {
            int count = 0;
            try
            {
                if (!File.Exists(path)) return 0;
                string[] lines = File.ReadAllLines(path);
                for (int i = lines.Length - 1; i >= 0; i--)
                {
                    string[] parts = lines[i].Split('|');
                    uint pid; long created;
                    if (parts.Length < 2 || !uint.TryParse(parts[0], out pid) || !long.TryParse(parts[1], out created)) continue;
                    if (Proc.CreationTime(pid) == created && Proc.Resume(pid)) count++;
                }
                File.Delete(path);
                if (log && count > 0) Log("Resumed " + count + " process(es) left frozen by a previous run.");
            }
            catch { }
            return count;
        }

        protected override void ExitThreadCore()
        {
            ResumeAll("helper exiting");
            poll.Stop();
            resumeTimer.Stop();
            if (displayNotify != IntPtr.Zero) Native.UnregisterPowerSettingNotification(displayNotify);
            if (window != null) window.DestroyHandle();
            base.ExitThreadCore();
        }

        static readonly object logLock = new object();
        public static void Log(string msg)
        {
            lock (logLock)
            {
                try
                {
                    Directory.CreateDirectory(DataDir);
                    FileInfo fi = new FileInfo(LogPath);
                    if (fi.Exists && fi.Length > 512 * 1024)
                    {
                        string old = LogPath + ".1";
                        if (File.Exists(old)) File.Delete(old);
                        File.Move(LogPath, old);
                    }
                    File.AppendAllText(LogPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + msg + Environment.NewLine);
                }
                catch { }
            }
        }

        [STAThread]
        static int Main(string[] args)
        {
            string arg = args.Length > 0 ? args[0].ToLowerInvariant() : "";

            if (arg == "--exit")
            {
                try
                {
                    using (EventWaitHandle e = EventWaitHandle.OpenExisting(ExitEventName)) e.Set();
                }
                catch { }
                return 0;
            }

            if (arg == "--resume-orphans")
            {
                int total = 0;
                try
                {
                    if (Directory.Exists(DataDir))
                        foreach (string f in Directory.GetFiles(DataDir, "suspended-*.txt"))
                            total += ResumeOrphans(f, false);
                }
                catch { }
                return total;
            }

            // Physical pixels, so the fullscreen check is correct at any display scaling.
            try { Native.SetProcessDpiAwarenessContext(new IntPtr(-4)); }
            catch { try { Native.SetProcessDPIAware(); } catch { } }

            bool created;
            using (Mutex m = new Mutex(true, "Local\\AllySleepFix_Helper", out created))
            {
                if (!created) return 0;
                using (EventWaitHandle exitEvt = new EventWaitHandle(false, EventResetMode.ManualReset, ExitEventName))
                {
                    exitEvt.Reset();
                    Application.EnableVisualStyles();
                    Application.Run(new Helper(exitEvt));
                }
            }
            return 0;
        }
    }
}
