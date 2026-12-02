using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Threading;
using System.Windows.Forms;

namespace LolPresenceUninstall
{
    internal static class Program
    {
        [STAThread]
        private static void Main(string[] args)
        {
            // 被复制到临时目录后的清理模式：args = <安装目录> --cleanup
            if (args.Length >= 2 && args[1] == "--cleanup")
            {
                Cleanup.Run(args[0]);
                return;
            }
            // 自检: -dryrun <目录> 只列出会删什么，不删任何东西
            if (args.Length >= 2 && args[0] == "-dryrun")
            {
                System.Collections.Generic.List<string> dirs, files;
                bool removeRoot;
                Cleanup.Plan(args[1], false, out dirs, out files, out removeRoot);
                Console.WriteLine("会删除的目录:");
                foreach (var d in dirs) Console.WriteLine("  " + d);
                Console.WriteLine("会删除的文件:");
                foreach (var f in files) Console.WriteLine("  " + f);
                Console.WriteLine("安装目录本身: " + (removeRoot ? "删（删完为空）" : "保留（里面还有别的东西）"));
                return;
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new UninstallForm());
        }
    }

    internal static class Cleanup
    {
        public static void Run(string root)
        {
            try
            {
                // 给守护进程一点时间退出
                try { File.WriteAllText(Path.Combine(root, "data", "daemon.stop"), "1"); } catch { }
                Thread.Sleep(2500);

                Cmd("schtasks.exe", "/end /tn NekoTrakStatus", 8000);
                Cmd("schtasks.exe", "/delete /tn NekoTrakStatus /f", 8000);

                var adb = Path.Combine(root, "tools", "platform-tools", "adb.exe");
                if (File.Exists(adb)) Cmd(adb, "kill-server", 5000);

                RemoveShortcut(root);

                // 只删白名单里的东西；被占用就多试几次，仍失败则保留
                for (int i = 0; i < 3; i++)
                {
                    var left = DeleteOurFiles(root, false);
                    if (left.Count == 0) break;
                    Thread.Sleep(800);
                }
            }
            catch { }

            // 删除自己（延迟一下，避免文件被占用）
            try
            {
                var self = Process.GetCurrentProcess().MainModule.FileName;
                var psi = new ProcessStartInfo("cmd.exe",
                    "/c ping 127.0.0.1 -n 3 >nul & del /f /q \"" + self + "\"");
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                Process.Start(psi);
            }
            catch { }
        }

        // 只删这些——不认识的东西一律不碰
        private static readonly string[] OurFiles = {
            "NekoTrakStatus.exe", "LolPresenceUninstall.exe",
            "install.ps1", "README.md", "LICENSE",
            "start-daemon.bat", "start-daemon-silent.vbs", "phone-setup.bat",
            "daemon.stop", "daemon.lock"
        };
        private static readonly string[] OurDirs = { "core", "data", "tools" };

        /// <summary>按白名单删除本程序的文件；返回删不掉的项目</summary>
        /// <summary>算出会删哪些东西（不做任何删除动作）</summary>
        public static void Plan(string root, bool keepData,
            out System.Collections.Generic.List<string> dirs,
            out System.Collections.Generic.List<string> files,
            out bool removeRoot)
        {
            dirs = new System.Collections.Generic.List<string>();
            files = new System.Collections.Generic.List<string>();

            foreach (var d in OurDirs)
            {
                if (keepData && d.Equals("data", StringComparison.OrdinalIgnoreCase)) continue;
                var path = Path.Combine(root, d);
                if (Directory.Exists(path)) dirs.Add(path);
            }
            foreach (var f in OurFiles)
            {
                var path = Path.Combine(root, f);
                if (File.Exists(path)) files.Add(path);
            }

            // 目录本身只有在"删完之后为空"时才会被删
            removeRoot = false;
            try
            {
                var remainFiles = Directory.Exists(root) ? Directory.GetFiles(root).Length : 0;
                var remainDirs = Directory.Exists(root) ? Directory.GetDirectories(root).Length : 0;
                removeRoot = (remainFiles <= files.Count && remainDirs <= dirs.Count);
            }
            catch { }
        }

        public static System.Collections.Generic.List<string> DeleteOurFiles(string root, bool keepData)
        {
            var left = new System.Collections.Generic.List<string>();

            foreach (var d in OurDirs)
            {
                if (keepData && d.Equals("data", StringComparison.OrdinalIgnoreCase)) continue;
                var path = Path.Combine(root, d);
                if (!Directory.Exists(path)) continue;
                bool ok = false;
                for (int i = 0; i < 6 && !ok; i++)
                {
                    try { Directory.Delete(path, true); ok = !Directory.Exists(path); }
                    catch { Thread.Sleep(600); }
                }
                if (!ok) left.Add(path);
            }

            foreach (var f in OurFiles)
            {
                var path = Path.Combine(root, f);
                if (!File.Exists(path)) continue;
                bool ok = false;
                for (int i = 0; i < 6 && !ok; i++)
                {
                    try { File.Delete(path); ok = !File.Exists(path); }
                    catch { Thread.Sleep(400); }
                }
                if (!ok) left.Add(path);
            }

            // 目录空了才删它自己，否则留着（说明还有别人的东西）
            try
            {
                if (Directory.Exists(root)
                    && Directory.GetFiles(root).Length == 0
                    && Directory.GetDirectories(root).Length == 0)
                {
                    Directory.Delete(root, false);
                }
            }
            catch { }

            return left;
        }

        /// <summary>桌面快捷方式只删指向本程序目录的那个</summary>
        public static void RemoveShortcut(string root)
        {
            try
            {
                var lnk = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),
                    "NekoTrak 状态管家.lnk");
                if (!File.Exists(lnk)) return;

                var t = Type.GetTypeFromProgID("WScript.Shell");
                if (t != null)
                {
                    dynamic wsh = Activator.CreateInstance(t);
                    dynamic sc = wsh.CreateShortcut(lnk);
                    string target = (string)sc.TargetPath;
                    if (!string.IsNullOrEmpty(target) &&
                        !target.StartsWith(root, StringComparison.OrdinalIgnoreCase)) return;
                }
                File.Delete(lnk);
            }
            catch { }
        }

        /// <summary>只结束本安装目录下的 adb 进程</summary>
        public static void KillOurAdb(string root)
        {
            try
            {
                foreach (var p in Process.GetProcessesByName("adb"))
                {
                    try
                    {
                        var path = p.MainModule.FileName;
                        if (path != null && path.StartsWith(root, StringComparison.OrdinalIgnoreCase))
                        {
                            p.Kill();
                            p.WaitForExit(3000);
                        }
                    }
                    catch { }
                }
            }
            catch { }
        }

        /// <summary>只有含本程序文件的目录才算安装目录；绝不回退到父目录</summary>
        public static string DetectRoot()
        {
            var dir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');
            if (HasMarker(dir)) return dir;

            // 兼容旧布局：文件在上一级
            var up = Directory.GetParent(dir);
            if (up != null && HasMarker(up.FullName)) return up.FullName;

            return null;
        }

        public static bool HasMarker(string dir)
        {
            if (string.IsNullOrEmpty(dir)) return false;
            return File.Exists(Path.Combine(dir, "NekoTrakStatus.exe"))
                || File.Exists(Path.Combine(dir, "core", "lol-status.ps1"))
                || File.Exists(Path.Combine(dir, "lol-status.ps1"));
        }

        /// <summary>这些目录永远不许删</summary>
        public static bool IsUnsafe(string path)
        {
            if (string.IsNullOrEmpty(path)) return true;
            string p;
            try { p = Path.GetFullPath(path).TrimEnd('\\').ToLowerInvariant(); }
            catch { return true; }

            var guard = new System.Collections.Generic.List<string>();
            guard.Add(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
            guard.Add(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData));
            guard.Add(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData));
            guard.Add(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory));
            guard.Add(Environment.GetFolderPath(Environment.SpecialFolder.Windows));
            guard.Add(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles));
            guard.Add(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86));
            foreach (var g in guard)
            {
                if (string.IsNullOrEmpty(g)) continue;
                if (string.Equals(p, g.TrimEnd('\\').ToLowerInvariant(), StringComparison.Ordinal)) return true;
            }
            // 盘符根目录
            if (p.Length <= 3) return true;

            // 用户目录的任何直接子目录(桌面/下载/文档 等, 含 OneDrive 重定向的情况)
            try
            {
                var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)
                    .TrimEnd('\\').ToLowerInvariant();
                var parent = Path.GetDirectoryName(p);
                if (!string.IsNullOrEmpty(parent) &&
                    string.Equals(parent.TrimEnd('\\').ToLowerInvariant(), home, StringComparison.Ordinal))
                    return true;
            }
            catch { }

            return false;
        }

        public static void Cmd(string exe, string args, int ms)
        {
            try
            {
                var psi = new ProcessStartInfo(exe, args);
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                var p = Process.Start(psi);
                p.WaitForExit(ms);
            }
            catch { }
        }
    }

    public class UninstallForm : Form
    {
        private readonly Label _log = new Label();
        private readonly Button _go = new Button();
        private readonly CheckBox _keepData = new CheckBox();
        private readonly string _root;

        public UninstallForm()
        {
            _root = Cleanup.DetectRoot();
            if (string.IsNullOrEmpty(_root) || Cleanup.IsUnsafe(_root))
            {
                MessageBox.Show("没找到 LolPresence 的安装目录（本程序可能被单独复制出来了）。\r\n\r\n" +
                                "已中止，不会删除任何文件。请从安装目录里运行卸载程序。",
                                "无法卸载");
                Environment.Exit(0);
                return;
            }

            Text = "卸载 LolPresence";
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ClientSize = new Size(468, 302);
            BackColor = Color.FromArgb(250, 250, 252);
            Font = new Font("Microsoft YaHei UI", 9F);
            AutoScaleMode = AutoScaleMode.Dpi;

            var title = new Label();
            title.Text = "卸载 LolPresence";
            title.Font = new Font("Microsoft YaHei UI", 13F, FontStyle.Bold);
            title.ForeColor = Color.FromArgb(38, 38, 44);
            title.SetBounds(20, 16, 320, 28);
            Controls.Add(title);

            var path = new Label();
            path.Text = "安装目录：" + _root;
            path.ForeColor = Color.FromArgb(110, 110, 118);
            path.SetBounds(22, 50, 430, 20);
            Controls.Add(path);

            var warn = new Label();
            warn.Text = "会停止守护进程、删除开机自启任务、结束 adb、删除桌面快捷方式。\r\n" +
                        "NekoTrak 里那两条自定义文本要你自己删（不改别的软件的配置）。";
            warn.ForeColor = Color.FromArgb(150, 90, 30);
            warn.SetBounds(22, 78, 430, 44);
            Controls.Add(warn);

            _keepData.Text = "保留 data 目录（手机配对信息、对局缓存）";
            _keepData.SetBounds(22, 130, 400, 24);
            Controls.Add(_keepData);

            _log.SetBounds(22, 166, 432, 62);
            _log.ForeColor = Color.FromArgb(110, 110, 118);
            _log.Text = "";
            Controls.Add(_log);

            _go.Text = "开始卸载";
            _go.SetBounds(288, 246, 100, 34);
            _go.FlatStyle = FlatStyle.System;
            _go.Click += delegate { DoUninstall(); };
            Controls.Add(_go);

            var cancel = new Button();
            cancel.Text = "取消";
            cancel.SetBounds(394, 246, 60, 34);
            cancel.FlatStyle = FlatStyle.System;
            cancel.Click += delegate { Close(); };
            Controls.Add(cancel);
        }

        private void Step(string text)
        {
            _log.Text = text;
            Application.DoEvents();
        }

        private void DoUninstall()
        {
            _go.Enabled = false;
            try
            {
                Step("正在停止守护进程…");
                try { File.WriteAllText(Path.Combine(_root, "data", "daemon.stop"), "1"); } catch { }
                Thread.Sleep(2500);

                Step("正在删除开机自启任务…");
                Cleanup.Cmd("schtasks.exe", "/end /tn NekoTrakStatus", 8000);
                Cleanup.Cmd("schtasks.exe", "/delete /tn NekoTrakStatus /f", 8000);

                Step("正在结束 adb…");
                var adb = Path.Combine(_root, "tools", "platform-tools", "adb.exe");
                if (File.Exists(adb)) Cleanup.Cmd(adb, "kill-server", 5000);
                // adb server 不一定会自己退出；只杀本安装目录里的那个，
                // 别动用户别的工具(比如 scrcpy) 的 adb
                Cleanup.KillOurAdb(_root);
                Thread.Sleep(800);

                Step("正在删除桌面快捷方式…");
                Cleanup.RemoveShortcut(_root);

                if (_keepData.Checked)
                {
                    Step("正在删除程序文件（保留 data）…");
                    var left = Cleanup.DeleteOurFiles(_root, true);
                    if (left.Count == 0)
                    {
                        MessageBox.Show("已卸载。\r\n\r\n保留了 data 目录：" + Path.Combine(_root, "data") +
                                        "\r\n不需要的话手动删掉即可。\r\n\r\n别忘了在 NekoTrak 里删掉那两条自定义文本。",
                                        "卸载完成");
                    }
                    else
                    {
                        MessageBox.Show("已卸载，但下面这些没删掉（可能仍被占用，重启电脑后可手动删除）：\r\n\r\n" +
                                        string.Join("\r\n", left.ToArray()),
                                        "卸载完成（有残留）");
                    }
                    Cleanup.RemoveShortcut(_root);
                    Close();
                    return;
                }

                Step("正在删除全部文件…");
                var temp = Path.Combine(Path.GetTempPath(), "LolPresenceUninstall.exe");
                File.Copy(Application.ExecutablePath, temp, true);
                var psi = new ProcessStartInfo(temp, "\"" + _root + "\" --cleanup");
                psi.UseShellExecute = true;
                Process.Start(psi);
                Close();
            }
            catch (Exception ex)
            {
                _go.Enabled = true;
                MessageBox.Show("卸载出错：" + ex.Message + "\r\n\r\n可以手动删除目录：" + _root);
            }
        }
    }
}
