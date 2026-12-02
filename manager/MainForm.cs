using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Management;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;

namespace PresenceManager
{
    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
        }
    }

    public class MainForm : Form
    {
        private static readonly string Root = Loc.Root;
        private static readonly string Core = Loc.Core;
        private static readonly string Data = Loc.Data;
        private static readonly string LolScript = Path.Combine(Core, "lol-status.ps1");
        private static readonly string PhoneScript = Path.Combine(Core, "phone-status.ps1");
        private static readonly string DaemonScript = Path.Combine(Core, "presence-daemon.ps1");
        private static readonly string LockPath = Path.Combine(Data, "daemon.lock");
        private static readonly string BeatPath = Path.Combine(Data, "daemon-heartbeat.txt");
        private static readonly string OutLol = Path.Combine(Data, "out-lol.txt");
        private static readonly string OutPhone = Path.Combine(Data, "out-phone.txt");
        private static readonly string PhoneTxt = Path.Combine(Data, "phone.txt");
        private static readonly string AdbExe = Loc.Adb;

        private readonly Label _lblState = new Label();
        private readonly Label _lblBeat = new Label();
        private readonly TextBox _txtLol = new TextBox();
        private readonly TextBox _txtPhone = new TextBox();
        private readonly Label _lblSerial = new Label();
        private readonly Label _lblAuto = new Label();
        private const string TaskName = "NekoTrakStatus";
        private readonly CheckBox[] _switches = new CheckBox[11];

        private static readonly string[] SwitchVars =
        {
            "ShowChampion", "ShowKda", "ShowLevel", "ShowCs", "ShowAlive", "ShowRespawn", "ShowQueue", "ShowToday", "ShowResult", "ShowSpin", "ShowPhone"
        };
        private static readonly string[] SwitchNames =
        {
            "英雄名", "战绩 K/D/A", "等级", "补刀", "双方存活", "阵亡倒计时", "排队时长", "今日统计", "结算战绩", "心跳点", "手机状态"
        };

        private static readonly Color Ink = Color.FromArgb(38, 38, 44);
        private static readonly Color Sub = Color.FromArgb(110, 110, 118);
        private static readonly Color Green = Color.FromArgb(40, 160, 70);
        private static readonly Color Red = Color.FromArgb(200, 60, 60);

        private bool _loading;
        private int _staleCount;
        private int _autoRestarts;
        private bool _taskCachedValue;
        private DateTime _taskCheckedAt = DateTime.MinValue;

        public MainForm()
        {
            Text = "NekoTrak 状态管家";
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            ClientSize = new Size(500, 704);
            BackColor = Color.FromArgb(250, 250, 252);
            Font = new Font("Microsoft YaHei UI", 9F);
            AutoScaleMode = AutoScaleMode.Dpi;

            var title = new Label();
            title.Text = "NekoTrak 状态管家";
            title.Font = new Font("Microsoft YaHei UI", 13F, FontStyle.Bold);
            title.ForeColor = Ink;
            title.SetBounds(18, 14, 320, 30);
            Controls.Add(title);

            _lblState.Text = "●";
            _lblState.Font = new Font("Microsoft YaHei UI", 11F);
            _lblState.ForeColor = Color.Gray;
            _lblState.SetBounds(18, 48, 20, 22);
            Controls.Add(_lblState);

            _lblBeat.Text = "守护进程：检测中";
            _lblBeat.SetBounds(40, 50, 430, 20);
            _lblBeat.ForeColor = Sub;
            Controls.Add(_lblBeat);

            var g1 = MakeGroup("当前输出", 18, 78, 464, 132);
            g1.Controls.Add(MakeCaption("LoL 状态", 12, 24));
            _txtLol.SetBounds(12, 44, 438, 26);
            _txtLol.ReadOnly = true;
            _txtLol.BorderStyle = BorderStyle.FixedSingle;
            _txtLol.BackColor = Color.White;
            _txtLol.ForeColor = Ink;
            _txtLol.Font = new Font("Consolas", 10F);
            g1.Controls.Add(_txtLol);

            g1.Controls.Add(MakeCaption("手机状态", 12, 78));
            _txtPhone.SetBounds(12, 98, 438, 26);
            _txtPhone.ReadOnly = true;
            _txtPhone.BorderStyle = BorderStyle.FixedSingle;
            _txtPhone.BackColor = Color.White;
            _txtPhone.ForeColor = Ink;
            _txtPhone.Font = new Font("Consolas", 10F);
            g1.Controls.Add(_txtPhone);

            var g2 = MakeGroup("显示哪些内容（改完约 2 秒生效）", 18, 218, 464, 168);
            for (int i = 0; i < SwitchVars.Length; i++)
            {
                var cb = new CheckBox();
                cb.Text = SwitchNames[i];
                cb.ForeColor = Ink;
                cb.SetBounds(12 + (i % 3) * 148, 28 + (i / 3) * 34, 142, 24);
                cb.Tag = SwitchVars[i];
                cb.CheckedChanged += SwitchChanged;
                _switches[i] = cb;
                g2.Controls.Add(cb);
            }

            var g3 = MakeGroup("手机连接", 18, 396, 464, 104);
            _lblSerial.SetBounds(12, 24, 438, 20);
            _lblSerial.Text = "读取中…";
            _lblSerial.ForeColor = Sub;
            g3.Controls.Add(_lblSerial);

            var btnReconnect = MakeButton("重新连接", 12, 52, 104);
            btnReconnect.Click += delegate { AdbCommand("connect " + ReadSerial()); ReloadUi(); };
            g3.Controls.Add(btnReconnect);

            var btnPair = MakeButton("配对向导", 124, 52, 104);
            btnPair.Click += delegate { using (var f = new PairForm()) f.ShowDialog(this); ReloadUi(); };
            g3.Controls.Add(btnPair);

            var btnDevices = MakeButton("查看设备", 236, 52, 104);
            btnDevices.Click += delegate { AdbCommand("devices"); };
            g3.Controls.Add(btnDevices);

            var btnAdbTest = MakeButton("试读一次", 348, 52, 104);
            btnAdbTest.Click += delegate { AdbCommand("-s " + ReadSerial() + " shell dumpsys battery"); };
            g3.Controls.Add(btnAdbTest);

            var btnStart = MakeButton("启动守护", 18, 510, 148);
            btnStart.Click += delegate { StartDaemon(); ReloadUi(); };
            Controls.Add(btnStart);

            var btnStop = MakeButton("停止", 176, 510, 148);
            btnStop.Click += delegate { StopDaemon(); ReloadUi(); };
            Controls.Add(btnStop);

            var btnRestart = MakeButton("重启", 334, 510, 148);
            btnRestart.Click += delegate
            {
                StopDaemon();
                System.Threading.Thread.Sleep(500);
                StartDaemon();
                ReloadUi();
            };
            Controls.Add(btnRestart);

            var btnFolder = MakeButton("打开目录", 18, 550, 148);
            btnFolder.Click += delegate { RunShell("explorer.exe", Root); };
            Controls.Add(btnFolder);

            var btnLog = MakeButton("查看日志", 176, 550, 148);
            btnLog.Click += delegate { OpenLog(); };
            Controls.Add(btnLog);

            var btnDiag = MakeButton("一键诊断", 334, 550, 148);
            btnDiag.Click += delegate { using (var d = new DiagForm()) d.ShowDialog(this); };
            Controls.Add(btnDiag);

            var btnAutoOn = MakeButton("安装开机自启", 18, 590, 148);
            btnAutoOn.Click += delegate { InstallAutoStart(); };
            Controls.Add(btnAutoOn);

            var btnAutoOff = MakeButton("移除自启", 176, 590, 148);
            btnAutoOff.Click += delegate { RemoveAutoStart(); };
            Controls.Add(btnAutoOff);

            _lblAuto.SetBounds(334, 598, 148, 20);
            _lblAuto.ForeColor = Sub;
            _lblAuto.Text = "自启：检测中";
            Controls.Add(_lblAuto);

            var btnCopyLol = MakeButton("复制 LoL 那行", 18, 630, 144);
            btnCopyLol.Click += delegate { CopyLine("lol"); };
            Controls.Add(btnCopyLol);

            var btnCopyPhone = MakeButton("复制 手机 那行", 170, 630, 144);
            btnCopyPhone.Click += delegate { CopyLine("phone"); };
            Controls.Add(btnCopyPhone);

            var btnUninstall = MakeButton("卸载本程序", 334, 630, 148);
            btnUninstall.Click += delegate
            {
                var exe = Path.Combine(Root, "LolPresenceUninstall.exe");
                if (!File.Exists(exe)) { MessageBox.Show("找不到卸载程序：\r\n" + exe); return; }
                if (MessageBox.Show("确定要卸载吗？\r\n\r\n会停止守护进程、删除开机自启，然后删除程序文件。",
                        "确认卸载", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
                try
                {
                    var psi = new ProcessStartInfo(exe);
                    psi.UseShellExecute = true;
                    psi.WorkingDirectory = Root;
                    Process.Start(psi);
                    Close();
                }
                catch (Exception ex) { MessageBox.Show(ex.Message); }
            };
            Controls.Add(btnUninstall);

            var hint = new Label();
            hint.Text = "数据目录 " + Root + "　·　开关由守护进程热加载，不用重启";
            hint.ForeColor = Color.FromArgb(150, 150, 158);
            hint.SetBounds(18, 672, 470, 20);
            Controls.Add(hint);

            _loading = true;
            LoadSwitches();
            _loading = false;

            var timer = new Timer();
            timer.Interval = 1000;
            timer.Tick += delegate { ReloadUi(); };
            timer.Start();

            ReloadUi();
        }

        private GroupBox MakeGroup(string text, int x, int y, int w, int h)
        {
            var g = new GroupBox();
            g.Text = text;
            g.ForeColor = Sub;
            g.SetBounds(x, y, w, h);
            Controls.Add(g);
            return g;
        }

        private static Label MakeCaption(string text, int x, int y)
        {
            var l = new Label();
            l.Text = text;
            l.SetBounds(x, y, 200, 18);
            l.ForeColor = Color.FromArgb(130, 130, 138);
            return l;
        }

        private static Button MakeButton(string text, int x, int y, int w)
        {
            var b = new Button();
            b.Text = text;
            b.SetBounds(x, y, w, 32);
            b.FlatStyle = FlatStyle.System;
            return b;
        }

        private static string Read(string path)
        {
            try { return File.Exists(path) ? File.ReadAllText(path) : ""; }
            catch { return ""; }
        }

        private bool DaemonRunning()
        {
            try
            {
                using (var fs = new FileStream(LockPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None))
                {
                    return false;
                }
            }
            catch { return true; }
        }

        private void StartDaemon()
        {
            if (DaemonRunning()) return;
            if (!File.Exists(DaemonScript)) { MessageBox.Show("找不到 " + DaemonScript); return; }

            // 装了计划任务就走任务启动：最高权限、不弹 UAC
            if (TaskExists())
            {
                try
                {
                    var t = new ProcessStartInfo("schtasks.exe", "/run /tn " + TaskName);
                    t.CreateNoWindow = true;
                    t.UseShellExecute = false;
                    Process.Start(t);
                    return;
                }
                catch { }
            }

            var psi = new ProcessStartInfo("powershell.exe",
                "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + DaemonScript + "\"");
            psi.UseShellExecute = true;
            psi.WindowStyle = ProcessWindowStyle.Hidden;
            // 客户端是管理员启动的, 普通权限读不到它的命令行(拿不到 LCU 令牌)
            psi.Verb = "runas";
            try
            {
                Process.Start(psi);
            }
            catch (System.ComponentModel.Win32Exception)
            {
                MessageBox.Show("已取消提权：没有管理员权限读不到选人阶段（游戏内状态不受影响）");
            }
            catch (Exception ex) { MessageBox.Show(ex.Message); }
        }

        private bool TaskExists()
        {
            if ((DateTime.Now - _taskCheckedAt).TotalSeconds < 15) return _taskCachedValue;
            try
            {
                var psi = new ProcessStartInfo("schtasks.exe", "/query /tn " + TaskName);
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                var p = Process.Start(psi);
                p.StandardOutput.ReadToEnd();
                p.StandardError.ReadToEnd();
                p.WaitForExit(3000);
                _taskCachedValue = p.ExitCode == 0;
                _taskCheckedAt = DateTime.Now;
                return _taskCachedValue;
            }
            catch
            {
                _taskCheckedAt = DateTime.Now;
                return _taskCachedValue;
            }
        }

        private void RunElevated(string file, string args)
        {
            var psi = new ProcessStartInfo(file, args);
            psi.UseShellExecute = true;
            psi.Verb = "runas";
            psi.WindowStyle = ProcessWindowStyle.Hidden;
            Process.Start(psi).WaitForExit(20000);
        }

        private void InstallAutoStart()
        {
            try
            {
                var who = Environment.UserDomainName + "\\" + Environment.UserName;
                var xml =
                    "<?xml version=\"1.0\" encoding=\"UTF-16\"?>\r\n" +
                    "<Task version=\"1.2\" xmlns=\"http://schemas.microsoft.com/windows/2004/02/mit/task\">\r\n" +
                    "  <Triggers><LogonTrigger><Enabled>true</Enabled></LogonTrigger></Triggers>\r\n" +
                    "  <Principals><Principal id=\"Author\"><UserId>" + who + "</UserId><RunLevel>HighestAvailable</RunLevel></Principal></Principals>\r\n" +
                    "  <Settings><MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><ExecutionTimeLimit>PT0S</ExecutionTimeLimit><Enabled>true</Enabled></Settings>\r\n" +
                    "  <Actions Context=\"Author\"><Exec><Command>powershell.exe</Command><Arguments>-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + DaemonScript + "\"</Arguments></Exec></Actions>\r\n" +
                    "</Task>";

                var tmp = Path.Combine(Path.GetTempPath(), "nekotrak-task.xml");
                File.WriteAllText(tmp, xml, Encoding.Unicode);

                RunElevated("schtasks.exe", "/create /tn " + TaskName + " /xml \"" + tmp + "\" /f");

                // 旧的自启方式(启动文件夹里的 vbs)要去掉, 否则两个实例抢锁
                var old = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Startup), "start-daemon-silent.vbs");
                if (File.Exists(old)) { try { File.Delete(old); } catch { } }

                _taskCheckedAt = DateTime.MinValue;
                MessageBox.Show("已安装开机自启：登录时自动运行，最高权限，不会再弹 UAC。\r\n\r\n以后不用再打开这个管理器了。");
            }
            catch (System.ComponentModel.Win32Exception) { MessageBox.Show("已取消提权，自启没有安装"); }
            catch (Exception ex) { MessageBox.Show(ex.Message); }
            ReloadUi();
        }

        private void RemoveAutoStart()
        {
            try
            {
                RunElevated("schtasks.exe", "/delete /tn " + TaskName + " /f");
                _taskCheckedAt = DateTime.MinValue;
                MessageBox.Show("已移除开机自启");
            }
            catch (System.ComponentModel.Win32Exception) { MessageBox.Show("已取消提权，自启没有移除"); }
            catch (Exception ex) { MessageBox.Show(ex.Message); }
            ReloadUi();
        }

        private void StopDaemon()
        {
            // 守护进程可能是管理员权限起的, 先让它自己退出
            try { File.WriteAllText(Path.Combine(Root, "daemon.stop"), "1"); } catch { }
            for (int i = 0; i < 20 && DaemonRunning(); i++) System.Threading.Thread.Sleep(150);
            if (!DaemonRunning()) return;

            // 任务启动的进程: schtasks /end 可以直接结束(不需要管理员)
            try
            {
                var psi = new ProcessStartInfo("schtasks.exe", "/end /tn " + TaskName);
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                var p = Process.Start(psi);
                p.StandardOutput.ReadToEnd();
                p.StandardError.ReadToEnd();
                p.WaitForExit(5000);
            }
            catch { }
            for (int i = 0; i < 20 && DaemonRunning(); i++) System.Threading.Thread.Sleep(150);
            if (!DaemonRunning()) return;
            try
            {
                using (var searcher = new ManagementObjectSearcher(
                    "SELECT ProcessId, CommandLine FROM Win32_Process WHERE Name='powershell.exe'"))
                {
                    foreach (var mo in searcher.Get())
                    {
                        var cmd = Convert.ToString(mo["CommandLine"]);
                        if (cmd != null && cmd.IndexOf("presence-daemon.ps1", StringComparison.OrdinalIgnoreCase) >= 0)
                        {
                            try { Process.GetProcessById(Convert.ToInt32(mo["ProcessId"])).Kill(); } catch { }
                        }
                    }
                }
            }
            catch { }
        }

        private string ReadSerial()
        {
            return Read(PhoneTxt).Trim();
        }

        private void AdbCommand(string args)
        {
            if (!File.Exists(AdbExe)) { MessageBox.Show("找不到 adb：" + AdbExe); return; }
            if (ReadSerial().Length == 0 && args.IndexOf(" shell", StringComparison.Ordinal) > 0)
            {
                MessageBox.Show("手机还没配对，先点「配对向导」");
                return;
            }
            try
            {
                var psi = new ProcessStartInfo(AdbExe, args);
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                var p = Process.Start(psi);
                var outp = p.StandardOutput.ReadToEnd() + p.StandardError.ReadToEnd();
                p.WaitForExit(4000);
                MessageBox.Show(string.IsNullOrEmpty(outp.Trim()) ? "（无输出）" : outp.Trim(), "adb " + args);
            }
            catch (Exception ex) { MessageBox.Show(ex.Message); }
        }

        private void RunShell(string file, string args = "")
        {
            try
            {
                var psi = new ProcessStartInfo(file, args);
                psi.UseShellExecute = true;
                Process.Start(psi);
            }
            catch (Exception ex) { MessageBox.Show(ex.Message); }
        }

        private void OpenLog()
        {
            var log = Path.Combine(Data, "daemon.log");
            if (!File.Exists(log)) { MessageBox.Show("还没有日志"); return; }
            var lines = Read(log).Split('\n');
            var sb = new StringBuilder();
            int from = Math.Max(0, lines.Length - 30);
            for (int i = from; i < lines.Length; i++) sb.AppendLine(lines[i]);
            MessageBox.Show(sb.ToString(), "daemon.log 最近 30 行");
        }

        private void LoadSwitches()
        {
            foreach (var cb in _switches)
            {
                var name = (string)cb.Tag;
                var file = name == "ShowPhone" ? PhoneScript : LolScript;
                var m = Regex.Match(Read(file), @"(?m)^\s*\$" + name + @"\s*=\s*\$(true|false)");
                cb.Checked = m.Success && m.Groups[1].Value == "true";
            }
        }

        private void SwitchChanged(object sender, EventArgs e)
        {
            if (_loading) return;
            var cb = (CheckBox)sender;
            var name = (string)cb.Tag;
            var file = name == "ShowPhone" ? PhoneScript : LolScript;
            try
            {
                var text = Read(file);
                var pattern = @"(?m)^(\s*\$" + name + @"\s*=\s*)\$(true|false)";
                if (!Regex.IsMatch(text, pattern))
                {
                    MessageBox.Show("文件里找不到开关 " + name);
                    return;
                }
                text = Regex.Replace(text, pattern, "${1}$$" + (cb.Checked ? "true" : "false"));
                File.WriteAllText(file, text, new UTF8Encoding(true));
            }
            catch (Exception ex) { MessageBox.Show("写入失败：" + ex.Message); }
        }

        private void CopyLine(string which)
        {
            var file = which == "phone" ? Path.Combine(Data, "out-phone.txt") : Path.Combine(Data, "out-lol.txt");
            var cmd = "cmd" + ".exe";
            var text = "${" + cmd + " /c type \"" + file + "\"}";
            try
            {
                Clipboard.SetText(text);
                MessageBox.Show(
                    "已复制：" + Environment.NewLine + Environment.NewLine + text +
                    Environment.NewLine + Environment.NewLine +
                    "粘到 NekoTrak 同步列表里新建的一条自定义文本；" +
                    "另一条请点旁边那个按钮单独复制。",
                    which == "phone" ? "已复制 手机 那行" : "已复制 LoL 那行");
            }
            catch (Exception ex) { MessageBox.Show("复制失败：" + ex.Message); }
        }

        private void ReloadUi()
        {
            bool running = DaemonRunning();
            _lblState.ForeColor = running ? Green : Red;
            var beat = Read(BeatPath).Trim();
            _lblBeat.Text = running
                ? "守护进程：运行中" + (beat.Length > 0 ? "　·　最后更新 " + beat : "")
                : "守护进程：未运行（点下面「启动守护」）";

            _txtLol.Text = Read(OutLol).Trim();
            _txtPhone.Text = Read(OutPhone).Trim();

            _lblAuto.Text = TaskExists() ? "自启：已安装" : "自启：未安装";
            _lblAuto.ForeColor = TaskExists() ? Green : Sub;

            // 心跳卡住超过 20 秒: 连续两次判定就自动重启一次(最多 3 次)
            if (running && beat.Length > 0)
            {
                DateTime t;
                if (DateTime.TryParse(beat, out t) && (DateTime.Now - t).TotalSeconds > 20)
                {
                    _staleCount++;
                    if (_staleCount >= 2 && _autoRestarts < 3)
                    {
                        _autoRestarts++;
                        _staleCount = 0;
                        StopDaemon();
                        StartDaemon();
                        _lblBeat.Text = "守护进程无响应，已自动重启（第 " + _autoRestarts + " 次）";
                        return;
                    }
                }
                else
                {
                    _staleCount = 0;
                }
            }

            var serial = ReadSerial();
            _lblSerial.Text = serial.Length == 0
                ? "未配对：点「配对向导」走一次无线调试配对"
                : "设备：" + serial;
        }
    }
}
