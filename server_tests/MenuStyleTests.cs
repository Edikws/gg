// Compile together with Launcher/MenuStyle.cs. Uses only synthetic data in memory.
using System;
using System.IO;

namespace TBClientLauncher
{
    internal static class MenuStyleTests
    {
        private const string Original =
            "\"Scheme\"\r\n{\r\n" +
            "\tListPanel.BgColor \"18 20 25 255\"\r\n" +
            "\t\"Frame.BgColor\"\t\"33 36 43 255\"\r\n" +
            "\tMainMenu.TextColor \"243 246 250 255\"\r\n" +
            "\tMainMenu.ArmedTextColor \"255 143 40 255\" // keep\r\n" +
            "\t\"MainMenu.DepressedTextColor\" \"255 201 145 255\"\r\n" +
            "\t\"MainMenu.MenuItemHeight\"\t\"32\"\r\n" +
            "\tPropertySheet.SelectedTextColor \"255 149 62 255\"\r\n" +
            "\t\"Button.ArmedTextColor\" \"255 149 62 255\"\r\n" +
            "\tShadow \"172 69 6 255\"\r\n" +
            "\t// Unrelated \"255 149 62 255\" \u00ff\u0080\r\n}\r\n";

        private static void Check(bool ok, string description)
        {
            if (!ok) throw new Exception(description);
        }

        private static void MustReject(string source)
        {
            try { MenuStyle.Render(source, 2, true); }
            catch (InvalidDataException) { return; }
            throw new Exception("Invalid or edited source accepted");
        }

        public static int Main()
        {
            string[] colors = { "255 143 40", "65 211 255", "104 232 163", "192 155 255" };
            Check(MenuStyle.Render(Original, 0, false) == Original, "original was not preserved");
            Check(!MenuStyle.MatchesStyle(Original, null), "missing active scheme");
            Check(!MenuStyle.MatchesStyle(Original, Original + "// user edit"), "manual edit");
            foreach (bool compact in new[] { false, true })
            {
                for (int i = 0; i < colors.Length; ++i)
                {
                    string text = MenuStyle.Render(Original, i, compact);
                    string highlight = i == 0 ? "255 149 62" : colors[i];
                    Check(text.Contains("MainMenu.ArmedTextColor \"" + colors[i] + " 255\" // keep\r\n"), "hover");
                    Check(text.Contains("PropertySheet.SelectedTextColor \"" + highlight + " 255\""), "tab color");
                    Check(text.Contains("\"Button.ArmedTextColor\" \"" + highlight + " 255\""), "button color");
                    Check(text.Contains("\"MainMenu.MenuItemHeight\"\t\"" + (compact ? "24" : "32") + "\""), "spacing");
                    Check(text.Contains("MainMenu.TextColor \"243 246 250 255\""), "base text");
                    Check(text.EndsWith("// Unrelated \"255 149 62 255\" \u00ff\u0080\r\n}\r\n", StringComparison.Ordinal),
                        "comments and arbitrary bytes");
                    Check(MenuStyle.MatchesStyle(Original, text), "previous variant rejected");
                    Check(!MenuStyle.MatchesStyle(Original, text.Replace("243 246", "243 245")), "user override");
                    if (i > 0) Check(!text.Contains("255 201 145 255") && !text.Contains("172 69 6 255"), "palette");
                }
            }
            string lf = Original.Replace("\r\n", "\n").Replace("\"MainMenu.MenuItemHeight\"", "MainMenu.MenuItemHeight");
            Check(MenuStyle.Render(lf, 1, true).Contains("MainMenu.MenuItemHeight\t\"24\"\n"), "unquoted, LF");
            MustReject(Original.Replace("32\"", "31\""));
            MustReject(Original.Replace("Frame.BgColor", "Other.BgColor"));
            MustReject(Original + "MainMenu.ArmedTextColor \"255 143 40 255\"\n");
            foreach (int invalid in new[] { -1, 4 })
            {
                try { MenuStyle.Render(Original, invalid, false); }
                catch (ArgumentOutOfRangeException) { continue; }
                throw new Exception("Invalid accent accepted");
            }
            Console.WriteLine("[OK] TopBoost theme: 4 accents, 2 spacings, previous variants and manual edits.");
            return 0;
        }
    }
}
