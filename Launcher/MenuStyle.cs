using System;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;

namespace TBClientLauncher
{
    internal static class MenuStyle
    {
        // Match the byte-preserving encoding used by New-TB240Resources.ps1.
        private static readonly Encoding Latin = Encoding.GetEncoding(28591);
        private static readonly string[] Accent = {
            "255 143 40", "65 211 255", "104 232 163", "192 155 255"
        };
        private static readonly string[] Pressed = {
            "255 201 145", "160 233 255", "176 244 206", "222 202 255"
        };
        private static readonly string[] Shadow = {
            "172 69 6", "20 112 158", "27 133 84", "104 72 165"
        };
        private static readonly object Sync = new object();

        private static string Property(string text, string key, string original, string value, bool optional)
        {
            // Only replace complete VGUI values. Keep indentation, quotes, comments and CR/LF.
            string name = Regex.Escape(key);
            var rule = new Regex("(?m)^([ \\t]*(?:\"" + name + "\"|" + name +
                ")[ \\t]+\")([^\"\\r\\n]*)(\")");
            MatchCollection hits = rule.Matches(text);
            if (optional && hits.Count == 0) return text;
            if (hits.Count != 1 || hits[0].Groups[2].Value != original)
                throw new InvalidDataException("Схема TopBoost изменена или не распознана. Проверь " + key + ".");
            return rule.Replace(text, "${1}" + value + "${3}");
        }

        // The only input to the renderer is the immutable, original TopBoost scheme.
        internal static string Render(string source, int accent, bool compact)
        {
            if (accent < 0 || accent >= Accent.Length) throw new ArgumentOutOfRangeException("accent");
            string text = Property(source, "ListPanel.BgColor", "18 20 25 255", "18 20 25 255", false);
            text = Property(text, "Frame.BgColor", "33 36 43 255", "33 36 43 255", false);
            text = Property(text, "MainMenu.ArmedTextColor", "255 143 40 255", Accent[accent] + " 255", false);
            text = Property(text, "MainMenu.DepressedTextColor", "255 201 145 255", Pressed[accent] + " 255", true);
            text = Property(text, "MainMenu.MenuItemHeight", "32", compact ? "24" : "32", false);
            text = Property(text, "PropertySheet.SelectedTextColor", "255 149 62 255",
                accent == 0 ? "255 149 62 255" : Accent[accent] + " 255", false);
            if (accent == 0) return text;

            // Other controls in theme.ps1 share the two original orange palette entries.
            return Regex.Replace(text, "(?m)^([ \\t]*\"?[A-Za-z0-9_.-]+\"?[ \\t]+\")(255 149 62|172 69 6)( 255\")",
                delegate(Match m) {
                    return m.Groups[1].Value + (m.Groups[2].Value == "172 69 6" ? Shadow[accent] : Accent[accent])
                        + m.Groups[3].Value;
                });
        }

        internal static bool MatchesStyle(string original, string current)
        {
            if (current == null) return false;
            if (current == original) return true;
            for (int i = 0; i < Accent.Length; ++i)
                if (current == Render(original, i, false) || current == Render(original, i, true)) return true;
            return false;
        }

        private static void PlainDirectory(string path)
        {
            var dir = new DirectoryInfo(path);
            if (dir.Parent != null) PlainDirectory(dir.Parent.FullName);
            if (!dir.Exists || (dir.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new IOException("Проверь папку темы. Ссылки не поддерживаются.");
        }

        private static string Read(string path)
        {
            PlainDirectory(Path.GetDirectoryName(path));
            FileAttributes flags;
            try { flags = File.GetAttributes(path); }
            catch (FileNotFoundException) { return null; }
            if ((flags & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
                throw new IOException("Необычный файл или ссылка: " + Path.GetFileName(path));
            using (var stream = File.OpenRead(path))
            {
                if (stream.Length > 262162) throw new InvalidDataException("Слишком большой файл темы.");
                using (var reader = new BinaryReader(stream))
                    return Latin.GetString(reader.ReadBytes((int)stream.Length));
            }
        }

        private static void Save(string path, string expected, string value)
        {
            if (expected == value) return;
            string temp = path + "." + Guid.NewGuid().ToString("N");
            string previous = temp + ".old";
            PlainDirectory(Path.GetDirectoryName(path));
            bool created = false;
            try
            {
                using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    created = true;
                    byte[] data = Latin.GetBytes(value);
                    stream.Write(data, 0, data.Length);
                    stream.Flush(true);
                }
                if (Read(temp) != value || Read(path) != expected)
                    throw new IOException("Файлы темы изменились во время записи. Повтори попытку.");
                if (expected == null)
                {
                    File.Move(temp, path); // Never overwrite an existing .bak.
                    created = false;
                    return;
                }
                File.Replace(temp, path, previous);
                created = false;
                // Preserve any edit made between the final check and the atomic replacement.
                if (Read(previous) != expected)
                {
                    if (Read(path) == value) File.Replace(previous, path, null);
                    throw new IOException("Файл темы изменился во время сохранения.");
                }
                File.Delete(previous);
            }
            finally { if (created) File.Delete(temp); }
        }

        private static void Change(string game, int accent, bool compact, bool restore)
        {
            string root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
#if TB_MODERN_240
                ModernBuild.Folder);
#else
                "TBClient-Test-240");
#endif
            if (String.IsNullOrWhiteSpace(game) || Path.GetPathRoot(root).Length != 3 ||
                !String.Equals(Path.GetFullPath(game).TrimEnd('\\'), root, StringComparison.OrdinalIgnoreCase))
                throw new IOException("Для настройки меню нужна тестовая копия TBClient 2.4.0.");
            string marker = Read(Path.Combine(root, "tb-base-240.txt"));
            if (marker == null || marker.TrimEnd('\r', '\n') != "TBClient-Menu-240-v1")
                throw new IOException("Проверь файл tb-base-240.txt в тестовой копии.");

            string folder = Path.Combine(root, @"cstrike\resource");
            string theme = Path.Combine(folder, @"schemes\TrackerScheme_TopBoost.res");
            string active = Path.Combine(folder, "TrackerScheme.res");
            if (restore && (!File.Exists(theme) || !File.Exists(theme + ".bak"))) return;
            string current = Read(theme);
            if (current == null) throw new FileNotFoundException("Тема TopBoost не установлена.", theme);
            string backup = Read(theme + ".bak");
            string original = backup ?? current;
            string next = Render(original, accent, compact);
            if (restore) next = original;
            if (!MatchesStyle(original, current))
                throw new IOException("Тема TopBoost изменена вручную. Файл оставлен без изменений.");

            string selected = Read(active);
            bool updateActive = MatchesStyle(original, selected);
            if (updateActive)
            {
                string activeBackup = Read(active + ".bak");
                if (activeBackup != null && activeBackup != original) updateActive = false;
                else if (activeBackup == null && selected != original) updateActive = false;
                else if (activeBackup == null) Save(active + ".bak", null, original);
            }
            if (backup == null) Save(theme + ".bak", null, original);
            Save(theme, current, next);
            if (!updateActive) return;
            try { Save(active, selected, next); }
            catch
            {
                Save(theme, next, current);
                throw;
            }
        }

        public static void Apply(string game, int accent, bool compact)
        {
            lock (Sync) Change(game, accent, compact, false);
        }

        public static void Restore(string game)
        {
            lock (Sync) Change(game, 0, false, true);
        }
    }
}
