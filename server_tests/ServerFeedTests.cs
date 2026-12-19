// Compile in the same test assembly as Launcher/ServerFeed.cs, without the launcher.
// Offline only: no HTTP, UDP or game process, including in cancellation checks.
using System;
using System.Collections.Generic;
using System.Text;
using System.Threading;

namespace TBClientLauncher
{
    internal static class ServerFeedTests
    {
        private static int checks;

        private static void Check(bool ok, string reason)
        {
            if (!ok) throw new Exception(reason);
            checks++;
        }

        private static byte[] Answer(bool old, bool mod)
        {
            var packet = new List<byte>(new byte[] {255,255,255,255});
            if (old)
            {
                packet.Add(0x6D);
                packet.AddRange(Encoding.ASCII.GetBytes("127.0.0.1:5\0"));
                packet.AddRange(Encoding.GetEncoding(1251).GetBytes("Сервер\0"));
            }
            else
            {
                packet.AddRange(new byte[] {0x49,48});
                packet.AddRange(Encoding.UTF8.GetBytes("Сервер\r\n\u202E<>&{} ✨ TB\0"));
            }
            packet.AddRange(Encoding.ASCII.GetBytes("$2000$_xmas\0cstrike\0Counter-Strike\0"));
            if (old)
            {
                packet.AddRange(new byte[] {13,32,48,100,108,0,(byte)(mod ? 1 : 0)});
                if (mod) packet.AddRange(new byte[13]);
                packet.AddRange(new byte[] {1,3});
            }
            else
            {
                packet.AddRange(new byte[] {10,0,13,32,3,100,108,0,1});
                packet.AddRange(Encoding.ASCII.GetBytes("1.0\0"));
            }
            return packet.ToArray();
        }

        public static int Main()
        {
            var defaults = ServerFeed.Defaults();
            Check(defaults.Length == 4 && defaults[0].Address == "91.211.118.106:27015" &&
                defaults[1].Address == "57.128.252.192:27015" &&
                defaults[2].Address == "57.128.252.192:27016" &&
                defaults[3].Address == "57.128.252.192:27018", "fallback list");
            foreach (var row in defaults) Check(!row.Online && row.Name == "" && row.Map == "" &&
                row.Ping == -1 && ServerFeed.IsValidAddress(row.Address), "empty initial card");

            const string rows = "\uFEFF1.1.1.1:1\r\n\n1.1.1.1:1\r8.8.8.8:65535";
            var cards = ServerFeed.ParseList(rows);
            Check(cards.Length == 2 && cards[0].Address == "1.1.1.1:1" &&
                cards[1].Address == "8.8.8.8:65535", "BOM, CR/LF, order, duplicate, max port");
            const string five = rows + "\n1.1.1.1:2\n1.1.1.1:3\n1.1.1.1:4";
            Check(ServerFeed.ParseList(five)[3].Address == "1.1.1.1:3", "first four distinct");
            Check(ServerFeed.ParseList(five + "\n127.0.0.1:27015")[0].Address == defaults[0].Address,
                "reject invalid tail");
            Check(ServerFeed.ParseList(new string('\n',65536) + rows)[0].Address == defaults[0].Address,
                "list byte limit");
            foreach (var text in new[] {null, "", " ", "\n", "\uFEFF", "https://example.org/", "<html>"})
                Check(ServerFeed.ParseList(text)[0].Address == defaults[0].Address, "fallback");
            foreach (var ip in new[] {"0.0.0.0","10.1.1.1","127.0.0.1","100.64.0.1","100.127.255.255",
                "169.254.169.254","172.16.0.1","172.31.255.255","192.168.1.1","192.0.0.10","192.0.2.7",
                "192.88.99.1","198.18.0.1","198.19.1.1","198.51.100.1","203.0.113.1","224.0.0.1",
                "255.255.255.255","01.1.1.1","1.1.256.1","::1","1.1.1","localhost","0x08080808","1.1.1.1 "})
                Check(!ServerFeed.IsValidAddress(ip + ":27015"), "non-public or noncanonical " + ip);
            foreach (var port in new[] {"0","01","-1","+1","65536","22\0"," 22","22 ", "22\n", "22;quit",
                "1 +exec", "22:8", "2\"","", "1\t"})
                Check(!ServerFeed.IsValidAddress("8.8.8.8:" + port), "bad port " + port);

            var challenge = new byte[] {255,255,255,255,65,0,254,2,3};
            var first = ServerFeed.InfoRequest(null, 0);
            var retry = ServerFeed.InfoRequest(challenge, 9);
            Check(first.Length == 25 && first[0] == 255 && first[3] == 255 &&
                Encoding.ASCII.GetString(first,4,21) == "TSource Engine Query\0", "A2S_INFO");
            Check(retry.Length == first.Length + 4 && retry[25] == 0 && retry[26] == 254 && retry[28] == 3,
                "exact cookie");
            Check(ServerFeed.InfoRequest(challenge, 8) == null && ServerFeed.InfoRequest(challenge, 10) == null,
                "challenge size");
            challenge[0] = 254;
            Check(ServerFeed.InfoRequest(challenge, 9) == null, "reject split challenge");

            foreach (var mode in new[] {0,1,2})
            {
                byte[] answer = Answer(mode != 0, mode == 2);
                var card = ServerFeed.Defaults()[0];
                for (int n = 0; n < answer.Length; n++)
                    Check(!ServerFeed.ReadInfo(card, answer, n, 20) && !card.Online &&
                        card.Name == "" && card.Ping == -1, "truncated answer " + n);
                Check(!ServerFeed.ReadInfo(card, answer, answer.Length + 1, 20), "out of range");
                Check(ServerFeed.ReadInfo(card, answer, answer.Length, 20) && card.Online &&
                    card.Address == defaults[0].Address && card.Ping == 20 && card.Capacity == 32 &&
                    card.Players == 10 && card.Map == "$2000$_xmas" &&
                    card.Name == (mode == 0 ? "Сервер TB" : "Сервер"), "valid card " + mode);
                answer[0] = 254;
                Check(!ServerFeed.ReadInfo(card, answer, answer.Length, 0), "no split datagrams");
            }
            var invalid = Answer(true, false);
            invalid[invalid.Length - 1] = 15;
            Check(!ServerFeed.ReadInfo(defaults[0], invalid, invalid.Length, 20), "bot count");
            bool canceled = false;
            try { ServerFeed.Load(new CancellationToken(true)); }
            catch (OperationCanceledException) { canceled = true; }
            Check(canceled, "no network on pre-cancel");
            Console.WriteLine("[OK] ServerFeed: {0} offline checks.", checks);
            return 0;
        }
    }
}
