using System;
using System.Diagnostics;
using System.IO;
using System.IO.MemoryMappedFiles;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace TBClientLauncher
{
    internal static class ModernCardsTests
    {
        private static void Check(bool ok, string what)
        {
            if (!ok) throw new InvalidDataException("Modern cards: " + what);
        }

        private static void Reject(params ServerCard[] cards)
        {
            try { ModernCards.Arrange(null, cards); }
            catch (InvalidDataException) { return; }
            throw new Exception("Accepted a malformed server list.");
        }

        private static string Read(MemoryMappedViewAccessor view, int expected)
        {
            var watch = Stopwatch.StartNew();
            while (watch.ElapsedMilliseconds < 5000)
            {
                int seq = view.ReadInt32(0);
                if (seq != expected) { Thread.Sleep(5); continue; }
                Thread.MemoryBarrier();
                int length = view.ReadInt32(4);
                Check(length > 0 && length <= 8192 - 8, "size");
                byte[] buffer = new byte[length];
                Check(view.ReadArray(8, buffer, 0, length) == length, "payload");
                Thread.MemoryBarrier();
                if (view.ReadInt32(0) == seq) return new UTF8Encoding(false, true).GetString(buffer);
            }
            throw new TimeoutException("Missing card snapshot.");
        }

        public static void Main()
        {
            var original = ServerFeed.Defaults();
            Reject();
            Reject(original[0], original[0]);
            Reject(new ServerCard { Address = "127.0.0.1:27015" });
            Reject(new ServerCard { Address = original[0].Address + "\nquit" });
            Reject(original[0], original[1], original[2], original[3], original[0]);
            var shorter = ModernCards.Arrange(original, new[] { original[2], original[1] });
            Check(shorter[0] == original[2] && shorter[1] == original[1], "keep surviving slots");
            var info = new ProcessStartInfo { UseShellExecute = false };
            string name;
            using (var send = new ManualResetEventSlim(false))
            using (var feed = new ModernCards(cancel => {
                send.Wait(cancel);
                var next = ServerFeed.Defaults();
                next[1].Name = "Тест\t\n\0\r\u202e1";
                next[1].Map = new string('X', 100);
                next[1].Players = 3;
                next[1].Capacity = 32;
                next[1].Ping = 44;
                next[1].Online = true;
                Array.Reverse(next);
                return next;
            }))
            {
                feed.Attach(info);
                name = info.EnvironmentVariables["TB240_CARDS"];
                Check(Regex.IsMatch(name, @"\ALocal\\TB240Cards[a-f0-9]{32}\z"), "session mapping");
                using (var section = MemoryMappedFile.OpenExisting(name, MemoryMappedFileRights.Read))
                using (var view = section.CreateViewAccessor(0, 8192, MemoryMappedFileAccess.Read))
                {
                    string initial = "";
                    foreach (ServerCard card in original) initial += card.Address + "\t0\t0\t-1\t\t\n";
                    Check(Read(view, 2) == initial, "seed");
                    send.Set();
                    string expected = initial.Replace(original[1].Address + "\t0\t0\t-1\t\t\n",
                        original[1].Address + "\t3\t32\t44\tТест1\t" + new string('X', 40) + "\n");
                    Check(Read(view, 4) == expected, "UTF-8, filtering, stable order and same-IP ports");
                }
            }
            try
            {
                using (MemoryMappedFile.OpenExisting(name, MemoryMappedFileRights.Read))
                    throw new Exception("Mapping still exists after disposal.");
            }
            catch (FileNotFoundException) { }
            Console.WriteLine("[OK] Modern in-game cards: offline launch, live snapshot, ordering and cleanup.");
        }
    }
}
