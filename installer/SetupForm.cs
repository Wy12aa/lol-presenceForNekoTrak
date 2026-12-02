using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace LolPresenceSetup
{
    internal static class Program
    {
        [STAThread]
        private static void Main(string[] args)
        {
            if (args.Length >= 2 && args[0] == "-extract")
            {
                try { SetupForm.ExtractTo(args[1]); Console.WriteLine("ok"); }
                catch (Exception ex) { Console.WriteLine("fail: " + ex.Message); Environment.ExitCode = 1; }
                return;
            }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new SetupForm());
        }
    }

    public class SetupForm : Form
    {
        private readonly TextBox _dir = new TextBox();
        private readonly TextBox _log = new TextBox();
        private readonly Label _status = new Label();
        private readonly Button _go = new Button();
        private readonly Button _cancel = new Button();
        private readonly string _managerName = "NekoTrakStatus.exe";
        private bool _installed;
        private string _target;

        public SetupForm()
        {
            Text = "LolPresence 安装程序";
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            ClientSize = new Size(520, 432);
            BackColor = Color.FromArgb(250, 250, 252);
            Font = new Font("Microsoft YaHei UI", 9F);
            AutoScaleMode = AutoScaleMode.Dpi;

            var title = new Label();
            title.Text = "LolPresence";
            title.Font = new Font("Microsoft YaHei UI", 14F, FontStyle.Bold);
            title.ForeColor = Color.FromArgb(38, 38, 44);
            title.SetBounds(20, 16, 300, 30);
            Controls.Add(title);

            var sub = new Label();
            sub.Text = "把 LoL 对局状态和手机状态同步到 NekoTrak";
            sub.ForeColor = Color.FromArgb(110, 110, 118);
            sub.SetBounds(22, 48, 440, 20);
            Controls.Add(sub);

            var l1 = new Label();
            l1.Text = "安装到";
            l1.ForeColor = Color.FromArgb(110, 110, 118);
            l1.SetBounds(22, 82, 60, 20);
            Controls.Add(l1);

            _dir.SetBounds(22, 104, 392, 26);
            _dir.Text = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "LolPresence");
            Controls.Add(_dir);

            var btnBrowse = new Button();
            btnBrowse.Text = "浏览";
            btnBrowse.SetBounds(420, 103, 78, 28);
            btnBrowse.FlatStyle = FlatStyle.System;
            btnBrowse.Click += delegate
            {
                using (var d = new FolderBrowserDialog())
                {
                    d.SelectedPath = _dir.Text;
                    if (d.ShowDialog(this) == DialogResult.OK) _dir.Text = d.SelectedPath;
                }
            };
            Controls.Add(btnBrowse);

            _log.SetBounds(22, 142, 476, 218);
            _log.Multiline = true;
            _log.ReadOnly = true;
            _log.ScrollBars = ScrollBars.Vertical;
            _log.BackColor = Color.White;
            _log.Font = new Font("Consolas", 9F);
            _log.BorderStyle = BorderStyle.FixedSingle;
            _log.Text = "点「安装」开始。";
            Controls.Add(_log);

            _status.SetBounds(22, 370, 280, 20);
            _status.ForeColor = Color.FromArgb(110, 110, 118);
            Controls.Add(_status);

            _go.Text = "安装";
            _go.SetBounds(306, 384, 100, 34);
            _go.FlatStyle = FlatStyle.System;
            _go.Click += delegate
            {
                if (_installed) OpenManager();
                else DoInstall();
            };
            Controls.Add(_go);

            _cancel.Text = "取消";
            _cancel.SetBounds(414, 384, 84, 34);
            _cancel.FlatStyle = FlatStyle.System;
            _cancel.Click += delegate { Close(); };
            Controls.Add(_cancel);
        }

        private void Say(string line)
        {
            if (IsDisposed) return;
            if (InvokeRequired) { BeginInvoke(new Action<string>(Say), line); return; }
            _log.AppendText(line + Environment.NewLine);
            _log.SelectionStart = _log.TextLength;
            _log.ScrollToCaret();
        }

        private void DoInstall()
        {
            var dir = _dir.Text.Trim();
            if (dir.Length < 4) { MessageBox.Show("先选一个安装目录"); return; }
            _target = dir;
            _go.Enabled = false;
            _dir.Enabled = false;
            _log.Clear();
            _status.Text = "安装中…";

            try
            {
                Say("正在解压文件到 " + dir);
                StopDaemon(dir);
                ExtractTo(dir);
                Say("文件解压完成");
                StartInstallScript(dir);
            }
            catch (Exception ex)
            {
                _go.Enabled = true;
                _dir.Enabled = true;
                _status.Text = "安装失败";
                Say("失败：" + ex.Message);
            }
        }

        // 覆盖升级: 旧的守护进程还在跑时, adb.exe 会被占用导致解压失败,
        // 而且 presence-daemon.ps1 是启动时加载的, 不重启就换不掉。
        // 所以解压前先让它优雅退出(它会自己删掉 stop 文件)。
        private void StopDaemon(string dir)
        {
            var data = Path.Combine(dir, "data");
            var lockPath = Path.Combine(data, "daemon.lock");
            if (!File.Exists(lockPath)) return;

            try
            {
                using (var fs = new FileStream(lockPath, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) { }
                return;   // 锁能独占打开 -> 本来就没在跑
            }
            catch { }

            Say("检测到守护进程正在运行，先停下来再覆盖文件…");
            var stop = Path.Combine(data, "daemon.stop");
            try { File.WriteAllText(stop, ""); } catch { }

            for (int i = 0; i < 40; i++)
            {
                Thread.Sleep(200);
                try
                {
                    using (var fs = new FileStream(lockPath, FileMode.Open, FileAccess.ReadWrite, FileShare.None)) { }
                    break;
                }
                catch { }
            }
            // 万一它没来得及自己删, 留着会让新进程一启动就退出
            try { if (File.Exists(stop)) File.Delete(stop); } catch { }
            Say("旧进程已退出");
        }

        private Process _proc;
        private System.Windows.Forms.Timer _poll;
        private string _logPath;
        private long _shown;

        private void StartInstallScript(string dir)
        {
            _logPath = Path.Combine(dir, "data", "install.log");
            _shown = 0;

            var script = Path.Combine(dir, "install.ps1");
            if (!File.Exists(script)) throw new Exception("找不到 install.ps1");

            var psi = new ProcessStartInfo("powershell.exe",
                "-NoProfile -ExecutionPolicy Bypass -File \"" + script + "\"");
            psi.WorkingDirectory = dir;
            psi.UseShellExecute = false;
            psi.CreateNoWindow = true;
            psi.WindowStyle = ProcessWindowStyle.Hidden;

            _proc = new Process();
            _proc.StartInfo = psi;
            _proc.EnableRaisingEvents = true;
            _proc.Exited += delegate { BeginInvoke(new Action(OnScriptDone)); };
            _proc.Start();

            _poll = new System.Windows.Forms.Timer();
            _poll.Interval = 200;
            _poll.Tick += delegate { PumpLog(); };
            _poll.Start();
        }

        private void PumpLog()
        {
            try
            {
                if (_logPath == null || !File.Exists(_logPath)) return;
                string text;
                using (var fs = new FileStream(_logPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
                using (var sr = new StreamReader(fs, Encoding.UTF8))
                    text = sr.ReadToEnd();
                if (text.Length > _shown)
                {
                    var delta = text.Substring((int)_shown);
                    _shown = text.Length;
                    foreach (var line in delta.Replace("\r\n", "\n").Split('\n'))
                    {
                        if (line.Trim().Length > 0) Say(line);
                    }
                }
            }
            catch { }
        }

        private void OnScriptDone()
        {
            if (_poll != null) { _poll.Stop(); _poll.Dispose(); _poll = null; }
            PumpLog();

            try { TryShortcut(_target); } catch { }

            _installed = true;
            _go.Enabled = true;
            _go.Text = "打开管理器";
            _cancel.Text = "关闭";
            _status.Text = "安装完成";
            Say("");
            Say("安装完成，桌面已创建快捷方式。");
            Say("下一步：打开管理器 → 点「安装开机自启」→ 复制两行配置粘到 NekoTrak。");
        }

        private void OpenManager()
        {
            try
            {
                var dir = _target ?? _dir.Text.Trim();
                var exe = Path.Combine(dir, _managerName);
                var psi = new ProcessStartInfo(exe);
                psi.UseShellExecute = true;
                psi.WorkingDirectory = dir;
                Process.Start(psi);
                Close();
            }
            catch (Exception ex) { MessageBox.Show("打开失败：" + ex.Message); }
        }

        private void TryShortcut(string dir)
        {
            try
            {
                var t = Type.GetTypeFromProgID("WScript.Shell");
                if (t == null) return;
                dynamic wsh = Activator.CreateInstance(t);
                var lnk = wsh.CreateShortcut(Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.Desktop), "NekoTrak 状态管家.lnk"));
                lnk.TargetPath = Path.Combine(dir, _managerName);
                lnk.WorkingDirectory = dir;
                lnk.Description = "NekoTrak 状态管家";
                lnk.Save();
            }
            catch { }
        }

        public static void ExtractTo(string dir)
        {
            Directory.CreateDirectory(dir);
            var asm = Assembly.GetExecutingAssembly();
            string name = null;
            foreach (var n in asm.GetManifestResourceNames())
            {
                if (n.EndsWith("payload.zip", StringComparison.OrdinalIgnoreCase)) { name = n; break; }
            }
            if (name == null) throw new Exception("找不到安装载荷");

            using (var s = asm.GetManifestResourceStream(name))
            using (var zip = new ZipArchive(s, ZipArchiveMode.Read))
            {
                foreach (var e in zip.Entries)
                {
                    if (string.IsNullOrEmpty(e.Name)) continue;
                    var target = Path.Combine(dir, e.FullName);
                    var parent = Path.GetDirectoryName(target);
                    if (!Directory.Exists(parent)) Directory.CreateDirectory(parent);
                    e.ExtractToFile(target, true);
                }
            }
        }
    }
}
