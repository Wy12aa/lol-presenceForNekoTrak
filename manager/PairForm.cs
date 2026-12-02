using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Text;
using System.Windows.Forms;

namespace PresenceManager
{
    public class PairForm : Form
    {
        private static readonly string Root = Loc.Root;
        private static readonly string Data = Loc.Data;
        private static readonly string AdbExe = Loc.Adb;
        private static readonly string PhoneTxt = Path.Combine(Data, "phone.txt");

        private readonly TextBox _pairAddr = new TextBox();
        private readonly TextBox _pairCode = new TextBox();
        private readonly TextBox _connAddr = new TextBox();
        private readonly TextBox _log = new TextBox();
        private readonly Label _step1 = new Label();
        private readonly Label _step2 = new Label();

        private static readonly Color Ink = Color.FromArgb(38, 38, 44);
        private static readonly Color Sub = Color.FromArgb(110, 110, 118);
        private static readonly Color Ok = Color.FromArgb(40, 160, 70);
        private static readonly Color Bad = Color.FromArgb(200, 60, 60);

        public PairForm()
        {
            Text = "手机配对";
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ClientSize = new Size(468, 520);
            BackColor = Color.FromArgb(250, 250, 252);
            Font = new Font("Microsoft YaHei UI", 9F);
            AutoScaleMode = AutoScaleMode.Dpi;

            var title = new Label();
            title.Text = "手机配对（ADB 无线调试）";
            title.Font = new Font("Microsoft YaHei UI", 12F, FontStyle.Bold);
            title.ForeColor = Ink;
            title.SetBounds(18, 14, 400, 26);
            Controls.Add(title);

            _step1.Text = "1. 手机上：设置 → 关于手机 → 连点「版本号」7 次\r\n    开发者选项 → 无线调试 → 打开";
            _step1.ForeColor = Sub;
            _step1.SetBounds(18, 48, 430, 40);
            Controls.Add(_step1);

            var l2 = new Label();
            l2.Text = "2. 在无线调试里点「使用配对码配对设备」，弹窗里有两个值：";
            l2.ForeColor = Sub;
            l2.SetBounds(18, 96, 430, 20);
            Controls.Add(l2);

            var lAddr = new Label();
            lAddr.Text = "地址";
            lAddr.SetBounds(18, 124, 36, 20);
            lAddr.ForeColor = Sub;
            Controls.Add(lAddr);

            _pairAddr.SetBounds(58, 121, 200, 26);
            _pairAddr.Font = new Font("Consolas", 10F);
            _pairAddr.Text = "192.168.1.";
            Controls.Add(_pairAddr);

            var lCode = new Label();
            lCode.Text = "配对码";
            lCode.SetBounds(268, 124, 50, 20);
            lCode.ForeColor = Sub;
            Controls.Add(lCode);

            _pairCode.SetBounds(322, 121, 70, 26);
            _pairCode.Font = new Font("Consolas", 10F);
            _pairCode.MaxLength = 6;
            Controls.Add(_pairCode);

            var btnPair = new Button();
            btnPair.Text = "配对";
            btnPair.SetBounds(398, 120, 56, 28);
            btnPair.FlatStyle = FlatStyle.System;
            btnPair.Click += delegate { DoPair(); };
            Controls.Add(btnPair);

            _step2.Text = "3. 关掉弹窗，看「无线调试」页面本身，那里有另一个地址（端口不同）：";
            _step2.ForeColor = Sub;
            _step2.SetBounds(18, 160, 430, 20);
            Controls.Add(_step2);

            _connAddr.SetBounds(18, 186, 300, 26);
            _connAddr.Font = new Font("Consolas", 10F);
            _connAddr.Text = "192.168.1.";
            Controls.Add(_connAddr);

            var btnConn = new Button();
            btnConn.Text = "连接";
            btnConn.SetBounds(326, 185, 60, 28);
            btnConn.FlatStyle = FlatStyle.System;
            btnConn.Click += delegate { DoConnect(); };
            Controls.Add(btnConn);

            var btnDevices = new Button();
            btnDevices.Text = "看设备";
            btnDevices.SetBounds(394, 185, 60, 28);
            btnDevices.FlatStyle = FlatStyle.System;
            btnDevices.Click += delegate { Append(RunAdb("devices", 4000)); };
            Controls.Add(btnDevices);

            _log.SetBounds(18, 224, 436, 228);
            _log.Multiline = true;
            _log.ReadOnly = true;
            _log.ScrollBars = ScrollBars.Vertical;
            _log.BackColor = Color.White;
            _log.Font = new Font("Consolas", 9F);
            _log.Text = "这里会显示 adb 的输出。每一步做完看这里判断成功还是失败。";
            Controls.Add(_log);

            var btnDone = new Button();
            btnDone.Text = "完成";
            btnDone.SetBounds(288, 464, 80, 32);
            btnDone.FlatStyle = FlatStyle.System;
            btnDone.Click += delegate { Close(); };
            Controls.Add(btnDone);

            var btnClose = new Button();
            btnClose.Text = "关闭";
            btnClose.SetBounds(374, 464, 80, 32);
            btnClose.FlatStyle = FlatStyle.System;
            btnClose.Click += delegate { Close(); };
            Controls.Add(btnClose);
        }

        private void Append(string text)
        {
            if (string.IsNullOrEmpty(text)) return;
            _log.AppendText(Environment.NewLine + "────────────────" + Environment.NewLine + text.Trim());
        }

        private void DoPair()
        {
            var addr = _pairAddr.Text.Trim();
            var code = _pairCode.Text.Trim();
            if (addr.Length < 7 || code.Length < 4)
            {
                MessageBox.Show("地址和配对码都要填完整。地址形如 192.168.1.7:37123");
                return;
            }
            var outp = RunAdb("pair " + addr + " " + code, 15000);
            Append("adb pair " + addr + Environment.NewLine + outp);

            if (outp.IndexOf("Successfully paired", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                var ip = addr.Contains(":") ? addr.Substring(0, addr.IndexOf(':')) : addr;
                _connAddr.Text = ip + ":";
                _connAddr.Focus();
                _connAddr.SelectionStart = _connAddr.Text.Length;
                _log.AppendText(Environment.NewLine + "配对成功。现在填第 3 步的地址（无线调试页面上那个端口）。");
            }
        }

        private void DoConnect()
        {
            var addr = _connAddr.Text.Trim();
            if (addr.Length < 7 || addr.EndsWith(":"))
            {
                MessageBox.Show("要填完整的 IP:端口，端口在「无线调试」页面上");
                return;
            }
            var outp = RunAdb("connect " + addr, 10000);
            Append("adb connect " + addr + Environment.NewLine + outp);

            var dev = RunAdb("devices", 4000);
            Append(dev);

            if (dev.IndexOf(addr, StringComparison.Ordinal) >= 0 && dev.IndexOf("device", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                try
                {
                    File.WriteAllText(PhoneTxt, addr, new UTF8Encoding(false));
                    Append("已写入 phone.txt：" + addr + Environment.NewLine + "回到管理器点「重启」，手机状态就生效了。");
                }
                catch (Exception ex) { Append("写 phone.txt 失败：" + ex.Message); }
            }
        }

        private static string RunAdb(string args, int timeoutMs)
        {
            try
            {
                if (!File.Exists(AdbExe)) return "找不到 adb.exe：" + AdbExe;
                var psi = new ProcessStartInfo(AdbExe, args);
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.RedirectStandardOutput = true;
                psi.RedirectStandardError = true;
                var p = Process.Start(psi);
                var outp = p.StandardOutput.ReadToEnd() + p.StandardError.ReadToEnd();
                if (!p.WaitForExit(timeoutMs)) { try { p.Kill(); } catch { } return "（超时）"; }
                return string.IsNullOrEmpty(outp.Trim()) ? "（无输出）" : outp;
            }
            catch (Exception ex) { return "失败：" + ex.Message; }
        }
    }
}
