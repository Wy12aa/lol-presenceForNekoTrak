using System;
using System.IO;

namespace PresenceManager
{
    internal static class Loc
    {
        private static string _core;

        /// <summary>含脚本的目录（core）</summary>
        public static string Core
        {
            get
            {
                if (_core != null) return _core;

                var exeDir = AppDomain.CurrentDomain.BaseDirectory.TrimEnd('\\');

                // 新布局: <根>\core\*.ps1
                var c1 = Path.Combine(exeDir, "core");
                if (File.Exists(Path.Combine(c1, "lol-status.ps1"))) { _core = c1; return _core; }

                // 旧布局: 脚本就在 exe 旁边
                if (File.Exists(Path.Combine(exeDir, "lol-status.ps1"))) { _core = exeDir; return _core; }

                // 开发时从 manager\bin\... 运行
                var up = Directory.GetParent(exeDir);
                if (up != null)
                {
                    var c2 = Path.Combine(up.FullName, "core");
                    if (File.Exists(Path.Combine(c2, "lol-status.ps1"))) { _core = c2; return _core; }
                    if (File.Exists(Path.Combine(up.FullName, "lol-status.ps1"))) { _core = up.FullName; return _core; }
                }

                _core = Path.Combine(exeDir, "core");
                return _core;
            }
        }

        /// <summary>安装根目录</summary>
        public static string Root
        {
            get
            {
                var parent = Directory.GetParent(Core);
                return parent != null ? parent.FullName : Core;
            }
        }

        /// <summary>运行时数据目录</summary>
        public static string Data
        {
            get
            {
                var d = Path.Combine(Root, "data");
                try { if (!Directory.Exists(d)) Directory.CreateDirectory(d); } catch { }
                return d;
            }
        }

        /// <summary>adb 路径</summary>
        public static string Adb
        {
            get { return Path.Combine(Root, "tools", "platform-tools", "adb.exe"); }
        }
    }
}
