using System;
using System.Diagnostics;
using System.IO;
using System.Globalization;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("TBClient 2.4.0")]
[assembly: AssemblyDescription("TBClient 2.4.0 • TOP-BOOST.NET")]
[assembly: AssemblyCompany("TOP-BOOST.NET")]
[assembly: AssemblyProduct("TBClient 2.4.0")]
[assembly: AssemblyVersion("0.1.6.0")]
[assembly: AssemblyFileVersion("0.1.6.0")]

namespace TBClientLauncher
{
    internal sealed class Options
    {
        internal string Game;
        internal bool Check, Profile, AutoClose, Probe;

        // Never redirect an incomplete installation or an update awaiting recovery.
        static bool HasLocalGame(string root)
        {
            foreach (var name in new[] { "cstrike.exe", "cstrike", "tb-public.xml", "tb-pack-revision.txt", ".tbpack-work", PackTrust.Marker })
            {
                try { File.GetAttributes(Path.Combine(root,name)); return true; }
                catch (FileNotFoundException) { }
                catch (DirectoryNotFoundException) { }
            }
            return false;
        }

        internal static string DefaultGame(string launcherDirectory, string desktop, string local)
        {
            var dir=new DirectoryInfo(launcherDirectory);
            if (dir.Parent==null) return dir.FullName;
            string root=dir.FullName.TrimEnd('\\','/');
            bool onDesktop=!String.IsNullOrEmpty(desktop) &&
                String.Equals(root,desktop.TrimEnd('\\','/'),StringComparison.OrdinalIgnoreCase);
            bool fromBuild=dir.Name.Equals("out-240",StringComparison.OrdinalIgnoreCase) &&
                File.Exists(Path.Combine(dir.Parent.FullName,"Build-TBLauncher.ps1"));
            if ((!onDesktop && !fromBuild) || String.IsNullOrEmpty(local) || HasLocalGame(root)) return root;

            string test=Path.Combine(local,"TBClient-Test-240");
            if (fromBuild) return test;
            // A loose desktop copy may use the enrolled test game only. No directory search.
            if (!File.Exists(Path.Combine(test,"tb-public.xml")) || !File.Exists(Path.Combine(test,PackTrust.Marker))) return root;
            var trust=new PackTrust(test);
            if (trust.Exists(Path.Combine(test,".tbpack-work","pending"),false) ||
                (trust.Exists(Path.Combine(test,"cstrike.exe"),false) &&
                 trust.Exists(Path.Combine(test,"tb-pack-revision.txt"),false))) return test;
            return root;
        }

        internal static Options Parse(string[] args)
        {
            var config = new Options();
            const string usage = "TBClient.exe [--game \"путь к игре\"] [--check | --profile]";
            for (int i=0; i<args.Length; ++i)
            {
                switch (args[i].ToLowerInvariant())
                {
                    case "--game":
                    case "-game":
                        if (++i==args.Length || config.Game!=null || String.IsNullOrWhiteSpace(args[i]))
                            throw new ArgumentException(usage);
                        config.Game=args[i]; break;
                    case "--check": config.Check=true; break;
                    case "--profile": config.Profile=true; break;
                    case "--auto-close": config.AutoClose=true; break;
                    default: throw new ArgumentException(usage);
                }
            }
            if ((config.Check && config.Profile) || (!config.Check && config.AutoClose))
                throw new ArgumentException(usage);
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
#if TB_MODERN_240
            var modernRoot = Path.Combine(local, ModernBuild.Folder);
            config.Game = Path.GetFullPath(config.Game ?? modernRoot).TrimEnd('\\','/');
            if (!String.Equals(config.Game, modernRoot, StringComparison.OrdinalIgnoreCase) ||
                File.ReadAllText(Path.Combine(modernRoot, "tb-modern-240.txt")) != ModernBuild.MenuHash)
                throw new InvalidDataException("Для этой сборки нужна отдельная папка TBClient-Modern-240 с её версией меню.");
#else
            if (config.Game==null)
                config.Game=DefaultGame(AppDomain.CurrentDomain.BaseDirectory,
                    Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory),local);
            config.Game=Path.GetFullPath(config.Game).TrimEnd('\\','/');
#endif
            if (config.Game.Length<4 || config.Game[1]!=':' || config.Game[2]!='\\' ||
                !Directory.Exists(config.Game))
                throw new DirectoryNotFoundException("Не найдена папка TBClient.\n"+config.Game);
            Guid probe;
            string name=Path.GetFileName(config.Game);
            const string prefix="TBLauncher-Test-240-";
            config.Probe=config.Check &&
                String.Equals(Path.GetDirectoryName(config.Game),local,StringComparison.OrdinalIgnoreCase) &&
                name.StartsWith(prefix,StringComparison.Ordinal) && Guid.TryParseExact(name.Substring(prefix.Length),"N",out probe);
            return config;
        }
    }

    internal static class Program
    {
#if TB_MODERN_240
        internal const string Version="0.1.6 Modern";
#else
        internal const string Version="0.1.6";
#endif
        internal static void CheckIdle()
        {
            Process[] processes=Process.GetProcessesByName("cstrike");
            foreach (Process p in processes) p.Dispose();
            if (processes.Length!=0) throw new InvalidOperationException("Игра уже запущена. Закрой её перед обновлением.");
        }

        [STAThread]
        private static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.SetUnhandledExceptionMode(UnhandledExceptionMode.ThrowException);
            Options opt=null;
            try
            {
                opt=Options.Parse(args);
                string name=opt.Probe ? @"Local\"+Path.GetFileName(opt.Game) : @"Local\TBClientModernLauncher";
                using (var mutex = new Mutex(false,name))
                {
                    bool owns=false;
                    try
                    {
                        try { owns=mutex.WaitOne(0); }
                        catch (AbandonedMutexException) { owns=true; }
                        if (!owns) throw new InvalidOperationException("TBClient уже запущен. Сначала закрой игру и лаунчер.");
                        if (!opt.Probe) CheckIdle();
                        var player=new PlayerSession(opt.Game);
#if TB_MODERN_240
                        player.CheckNativeMenu();
                        try
                        {
#endif
                        if (opt.Profile)
                        {
                            // Profile mode skips PackUpdater but must enforce the same base.
                            new PackTrust(opt.Game);
                            player.EditProfile(null);
                            return 0;
                        }
                        Process game;
                        int status;
                        using (var window=new LauncherWindow(opt,player))
                        {
                            Application.Run(window);
                            game=window.GameProcess;
                            status=window.Result;
                        }
                        // Continue an opted-in session without keeping any launcher UI or artwork alive.
                        if (game!=null)
                        {
                            using (game)
                            {
                                // Process.Start only confirms creation. Report an early failure
                                // after the launcher window closes, even when sharing is off.
                                int failure = 0;
                                try
                                {
                                    if (game.WaitForExit(6000)) failure = game.ExitCode;
                                }
                                catch (InvalidOperationException) { }
                                catch (System.ComponentModel.Win32Exception) { }
                                if (failure != 0)
                                {
                                    status = 1;
                                    string code = "0x" + failure.ToString("X8", CultureInfo.InvariantCulture);
                                    string reason = code == "0xC0000005"
                                        ? "При запуске произошла ошибка доступа к памяти."
                                        : code == "0xFFFF7002"
                                        ? "Crashpad не смог получить снимок процесса. Код исходного сбоя неизвестен."
                                        : "Игра завершилась вскоре после запуска.";
                                    MessageBox.Show("cstrike.exe  ·  " + code + "\n" + reason +
                                        "\n\nПапка игры\n" + opt.Game + "\n\nЖурналы запуска\nlauncher.log и nitro_api.log",
                                        "TBClient 2.4.0  /  Игра завершилась", MessageBoxButtons.OK, MessageBoxIcon.Error);
                                }
                                try { player.Track(game); }
                                catch (Exception) { /* A statistics error must not interrupt the game. */ }
#if TB_MODERN_240
                                // Continue the live cards even when statistics are off.
                                game.WaitForExit();
#endif
                            }
                        }
                        return status;
#if TB_MODERN_240
                        }
                        finally { player.CloseCards(); }
#endif
                    }
                    finally { if (owns) mutex.ReleaseMutex(); }
                }
            }
            catch (Exception ex)
            {
                if (opt==null || !opt.AutoClose)
                    MessageBox.Show(ex.Message,"TBClient",MessageBoxButtons.OK,MessageBoxIcon.Error);
                return 1;
            }
        }
    }
}
