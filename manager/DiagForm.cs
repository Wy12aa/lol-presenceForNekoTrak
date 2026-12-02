using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Net;
using System.Text;
using System.Windows.Forms;

namespace PresenceManager
{
    public class DiagForm : Form
    {
        private static readonly string Root = Loc.Root;
        private static readonly string Core = Loc.Core;
        private static readonly string Data = Loc.Data;
        private static readonly string LockPath = Path.Combine(Data, "daemon.lock");
        private static readonly string BeatPath = Path.Combine(Data, "daemon-heartbeat.txt");
        private static readonly string LcuCache = Path.Combine(Data, "lcu.cache");
        private static readonly string OutLol = Path.Combine(Data, "out-lol.txt");
        private static readonly string OutPhone = Path.Combine(Data, "out-phone.txt");
        private static readonly string PhoneTxt = Path.Combine(Data, "phone.txt");
        private static readonly string AdbExe = Loc.Adb;
        private const string TaskName = "NekoTrakStatus";

        private static readonly string[] Titles =
        {
            "开机自启", "守护进程", "LoL 客户端接口", "手机 ADB", "输出文件"
        };

        private readonly Label[] _dots = new Label[5];
        private readonly Label[] _detail = new Label[5];
        private readonly Label _summary = new Label();

        private static readonly Color Ok = Color.FromArgb(40, 160, 70);
        private static readonly Color Warn = Color.FromArgb(210, 140, 20);
        private static readonly Color Bad = Color.FromArgb(200, 60, 60);
        private static readonly Color Sub = Color.FromArgb(110, 110, 118);

        public DiagForm()
        {
            Text = "一键诊断";
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ClientSize = new Size(520, 316);
            BackColor = Color.FromArgb(250, 250, 252);
            Font = new Font("Microsoft YaHei UI", 9F);
            AutoScaleMode = AutoScaleMode.Dpi;

            for (int i = 0; i < 5; i++)
            {
                var dot = new Label();
                dot.Text = "●";
                dot.Font = new Font("Microsoft YaHei UI", 11F);
                dot.ForeColor = Color.Gray;
                dot.SetBounds(20, 20 + i * 46, 20, 22);
                _dots[i] = dot;
                Controls.Add(dot);

                var t = new Label();
                t.Text = Titles[i];
                t.Font = new Font("Microsoft YaHei UI", 9F, FontStyle.Bold);
                t.ForeColor = Color.FromArgb(60, 60, 66);
                t.SetBounds(46, 20 + i * 46, 120, 20);
                Controls.Add(t);

                var d = new Label();
                d.Text = "检测中…";
                d.ForeColor = Sub;
                d.SetBounds(46, 40 + i * 46, 450, 20);
                _detail[i] = d;
                Controls.Add(d);
            }

            _summary.SetBounds(20, 248, 480, 20);
            _summary.ForeColor = Sub;
            Controls.Add(_summary);

            var btnAgain = new Button();
            btnAgain.Text = "重新检测";
            btnAgain.SetBounds(20, 272, 120, 32);
            btnAgain.FlatStyle = FlatStyle.System;
            btnAgain.Click += delegate { RunChecks(); };
            Controls.Add(btnAgain);

            var btnClose = new Button();
            btnClose.Text = "关闭";
            btnClose.SetBounds(400, 272, 100, 32);
            btnClose.FlatStyle = FlatStyle.System;
            btnClose.Click += delegate { Close(); };
            Controls.Add(btnClose);

            RunChecks();
        }

        private void Set(int i, Color color, string text)
        {
            _dots[i].ForeColor = color;
            _detail[i].Text = text;
        }

        private void RunChecks()
        {
            int bad = 0, warn = 0;

            // 1) 计划任务
            bool task = TaskExists();
            if (task) Set(0, Ok, "已安装（登录时自动运行，最高权限）");
            else { Set(0, Bad, "未安装 —— 开机不会自动跑，点管理器的「安装开机自启」"); bad++; }

            // 2) 守护进程 + 心跳
            bool running = DaemonRunning();
            string beat = Read(BeatPath).Trim();
            double age = -1;
            if (beat.Length > 0)
            {
                DateTime t;
                if (DateTime.TryParse(beat, out t)) age = (DateTime.Now - t).TotalSeconds;
            }
            if (!running) { Set(1, Bad, "未运行 —— 点「启动守护」"); bad++; }
            else if (age < 0) { Set(1, Warn, "运行中，但没有心跳记录"); warn++; }
            else if (age > 20) { Set(1, Bad, string.Format("运行中但已卡住（心跳停在 {0:F0} 秒前）—— 点「重启」", age)); bad++; }
            else Set(1, Ok, string.Format("运行中（心跳 {0:F0} 秒前）", age));

            // 3) LCU
            string lcu = CheckLcu();
            if (lcu.StartsWith("OK|")) Set(2, Ok, lcu.Substring(3));
            else if (lcu.StartsWith("WARN|")) { Set(2, Warn, lcu.Substring(5)); warn++; }
            else { Set(2, Bad, lcu.Substring(4)); bad++; }

            // 4) ADB
            string adb = CheckAdb();
            if (adb.StartsWith("OK|")) Set(3, Ok, adb.Substring(3));
            else if (adb.StartsWith("WARN|")) { Set(3, Warn, adb.Substring(5)); warn++; }
            else { Set(3, Bad, adb.Substring(4)); bad++; }

            // 5) 输出文件
            string l = Read(OutLol).Trim();
            string p = Read(OutPhone).Trim();
            if (l.Length == 0 && p.Length == 0)
            { Set(4, Warn, "两条都是空的（不在对局、手机也熄屏时会这样）"); warn++; }
            else
                Set(4, Ok, "LoL：[" + (l.Length == 0 ? "空" : l) + "]　手机：[" + (p.Length == 0 ? "空" : p) + "]");

            _summary.Text = bad == 0 && warn == 0
                ? "全部正常"
                : string.Format("发现 {0} 项异常、{1} 项提醒", bad, warn);
            _summary.ForeColor = bad > 0 ? Bad : (warn > 0 ? Warn : Ok);
        }

        private static string Read(string path)
        {
            try { return File.Exists(path) ? File.ReadAllText(path) : ""; }
            catch { return ""; }
        }

        private static bool DaemonRunning()
        {
            try
            {
                using (var fs = new FileStream(LockPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None))
                { return false; }
            }
            catch { return true; }
        }

        private static bool TaskExists()
        {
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
                return p.ExitCode == 0;
            }
            catch { return false; }
        }

        private static string CheckLcu()
        {
            var raw = Read(LcuCache).Trim();
            if (raw.Length == 0) return "BAD|还没有拿到客户端令牌（守护进程刚起或客户端没开）";
            var parts = raw.Split('|');
            if (parts.Length < 2) return "BAD|令牌文件格式异常";
            int port;
            if (!int.TryParse(parts[0], out port) || port <= 0)
                return "WARN|令牌获取失败（客户端是管理员启动的，守护进程权限不够？）";
            try
            {
                var body = HttpGet("https://127.0.0.1:" + port + "/lol-gameflow/v1/phase", parts[1], 900);
                return "OK|已连接（端口 " + port + "，当前 " + body.Trim().Trim('"') + "）";
            }
            catch (Exception ex)
            {
                return "BAD|连不上客户端接口（" + ex.Message + "）";
            }
        }

        private static string CheckAdb()
        {
            var serial = Read(PhoneTxt).Trim();
            if (serial.Length == 0) return "BAD|还没配对手机，点管理器里的「配对向导」";
            if (!File.Exists(AdbExe)) return "BAD|找不到 adb.exe";
            try
            {
                var psi = new ProcessStartInfo(AdbExe, "devices");
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.RedirectStandardOutput = true;
                var p = Process.Start(psi);
                var outp = p.StandardOutput.ReadToEnd();
                p.WaitForExit(3000);
                if (outp.IndexOf(serial, StringComparison.Ordinal) >= 0)
                    return "OK|已连接（" + serial + "）";
                return "WARN|设备不在列表中（" + serial + "）—— 点「重新连接」或手机重开无线调试";
            }
            catch (Exception ex) { return "BAD|adb 调用失败（" + ex.Message + "）"; }
        }

        private static string HttpGet(string url, string token, int timeoutMs)
        {
            ServicePointManager.ServerCertificateValidationCallback = delegate { return true; };
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12 | SecurityProtocolType.Tls;
            var req = (HttpWebRequest)WebRequest.Create(url);
            req.Proxy = null;
            req.Timeout = timeoutMs;
            req.ReadWriteTimeout = timeoutMs;
            req.KeepAlive = false;
            req.Headers.Add("Authorization",
                "Basic " + Convert.ToBase64String(Encoding.ASCII.GetBytes("riot:" + token)));
            using (var resp = req.GetResponse())
            using (var sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                return sr.ReadToEnd();
        }
    }
}
