using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net;
using System.Net.Cache;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace TBClientLauncher
{
    internal sealed class ServerCard
    {
        public string Address, Name = "", Map = "";
        public int Players, Capacity, Ping = -1;
        public bool Online;
    }

    // Run Load on a background thread. No player identity, cookies or game files are needed.
    internal static class ServerFeed
    {
        private const string Url = "https://top-boost.net/public/get_servers.php?type=gamemenu";
        private const int MaxList = 65536, MaxPacket = 4096, ListMs = 4000, InfoMs = 1600;
        private static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);

        internal static ServerCard[] Defaults()
        {
            return new[] {
                new ServerCard { Address = "91.211.118.106:27015" },
                new ServerCard { Address = "57.128.252.192:27015" },
                new ServerCard { Address = "57.128.252.192:27016" },
                new ServerCard { Address = "57.128.252.192:27018" }
            };
        }

        internal static bool IsValidAddress(string address)
        {
            IPEndPoint endpoint;
            return TryEndpoint(address, out endpoint);
        }

        private static bool TryEndpoint(string address, out IPEndPoint endpoint)
        {
            endpoint = null;
            if (String.IsNullOrEmpty(address) || address.Length > 21) return false;
            int colon = address.IndexOf(':');
            int port;
            IPAddress ip;
            if (colon < 7 || !IPAddress.TryParse(address.Substring(0, colon), out ip) ||
                ip.AddressFamily != AddressFamily.InterNetwork ||
                !Int32.TryParse(address.Substring(colon + 1), NumberStyles.None,
                    CultureInfo.InvariantCulture, out port) || port < 1 || port > 65535) return false;

            // Reject shorthand, leading zeroes, embedded NULs, game commands and whitespace.
            if (ip.ToString() + ":" + port.ToString(CultureInfo.InvariantCulture) != address) return false;
            byte[] b = ip.GetAddressBytes();
            int x = b[0], y = b[1], z = b[2];
            if (x == 0 || x == 10 || x == 127 || x >= 224 ||
                (x == 100 && y >= 64 && y <= 127) || (x == 169 && y == 254) ||
                (x == 172 && y >= 16 && y <= 31) || (x == 192 && y == 168) ||
                (x == 192 && y == 0 && (z == 0 || z == 2)) ||
                (x == 192 && y == 88 && z == 99) ||
                (x == 198 && (y == 18 || y == 19 || (y == 51 && z == 100))) ||
                (x == 203 && y == 0 && z == 113)) return false;
            endpoint = new IPEndPoint(ip, port);
            return true;
        }

        // Match the menu's all-or-nothing parser, including validation after the fourth slot.
        internal static ServerCard[] ParseList(string text)
        {
            if (String.IsNullOrEmpty(text) || text.Length > MaxList) return Defaults();
            if (text[0] == '\uFEFF') text = text.Substring(1);
            var cards = new List<ServerCard>(4);
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (string line in text.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
            {
                if (!IsValidAddress(line)) return Defaults();
                if (cards.Count < 4 && seen.Add(line)) cards.Add(new ServerCard { Address = line });
            }
            return cards.Count == 0 ? Defaults() : cards.ToArray();
        }

        private static ServerCard[] Download(HttpWebRequest request)
        {
            try
            {
                using (var response = (HttpWebResponse)request.GetResponse())
                {
                    if (response.StatusCode != HttpStatusCode.OK || response.ContentLength > MaxList)
                        return Defaults();
                    using (Stream stream = response.GetResponseStream())
                    {
                        byte[] data = new byte[MaxList + 1];
                        int used = 0;
                        while (used <= MaxList)
                        {
                            int n = stream.Read(data, used, data.Length - used);
                            if (n == 0)
                            {
                                if (response.ContentLength >= 0 && used != response.ContentLength)
                                    return Defaults();
                                return ParseList(Utf8.GetString(data, 0, used));
                            }
                            used += n;
                        }
                    }
                }
            }
            catch (WebException ex) { if (ex.Response != null) ex.Response.Close(); }
            catch (IOException) { }
            catch (ObjectDisposedException) { }
            catch (DecoderFallbackException) { }
            return Defaults();
        }

        private static ServerCard[] Fetch(CancellationToken cancel)
        {
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;
            var request = WebRequest.CreateHttp(Url);
            request.AllowAutoRedirect = false;
            request.Timeout = request.ReadWriteTimeout = ListMs;
            request.MaximumResponseHeadersLength = 16;
            request.CachePolicy = new RequestCachePolicy(RequestCacheLevel.NoCacheNoStore);
            request.UserAgent = "TBClient/2.4.0";
            // DNS and slow-drip HTTP replies can outlast HttpWebRequest.Timeout.
            var fetch = Task.Run(() => Download(request));
            try
            {
                return fetch.Wait(ListMs, cancel) ? fetch.Result : Defaults();
            }
            finally { if (!fetch.IsCompleted) request.Abort(); }
        }

        internal static ServerCard[] Load(CancellationToken cancel)
        {
            cancel.ThrowIfCancellationRequested();
            ServerCard[] cards = Fetch(cancel);
            cancel.ThrowIfCancellationRequested();
            var jobs = new List<Task>(cards.Length);
            var deadline = Stopwatch.StartNew();
            foreach (var card in cards)
                jobs.Add(Task.Run(() => Query(card, deadline, cancel)));
            Task.WaitAll(jobs.ToArray(), cancel);
            cancel.ThrowIfCancellationRequested();
            return cards;
        }

        // A2S_INFO only, optionally echo the same endpoint's four-byte challenge once.
        internal static byte[] InfoRequest(byte[] challenge, int length)
        {
            if (challenge != null && (length != 9 || !Header(challenge, length) ||
                challenge[4] != 0x41)) return null;
            byte[] query = Encoding.ASCII.GetBytes("TSource Engine Query\0");
            byte[] packet = new byte[4 + query.Length + (challenge == null ? 0 : 4)];
            packet[0] = packet[1] = packet[2] = packet[3] = 255;
            Buffer.BlockCopy(query, 0, packet, 4, query.Length);
            if (challenge != null) Buffer.BlockCopy(challenge, 5, packet, packet.Length - 4, 4);
            return packet;
        }

        private static bool Header(byte[] data, int length)
        {
            return data != null && length >= 5 && length <= MaxPacket && length <= data.Length &&
                data[0] == 255 && data[1] == 255 && data[2] == 255 && data[3] == 255;
        }

        private static void Query(ServerCard card, Stopwatch timer, CancellationToken cancel)
        {
            IPEndPoint target;
            if (!TryEndpoint(card.Address, out target)) return;
            try
            {
                using (var udp = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp))
                {
                    // A connected UDP socket only accepts datagrams from this endpoint.
                    udp.SendTimeout = 200;
                    udp.Connect(target);
                    byte[] reply = new byte[MaxPacket + 1];
                    byte[] query = InfoRequest(null, 0);
                    for (int i = 0; i < 2; i++)
                    {
                        if (cancel.IsCancellationRequested || timer.ElapsedMilliseconds >= InfoMs) return;
                        long sent = timer.ElapsedMilliseconds;
                        if (udp.Send(query) != query.Length) return;
                        int remaining = InfoMs - (int)timer.ElapsedMilliseconds;
                        if (remaining <= 0) return;
                        udp.ReceiveTimeout = remaining;
                        int n = udp.Receive(reply);
                        if (cancel.IsCancellationRequested) return;
                        int ping = Math.Max(1, (int)(timer.ElapsedMilliseconds - sent));
                        if (i == 0 && n == 9 && reply[4] == 0x41)
                        {
                            query = InfoRequest(reply, n);
                            if (query == null) return;
                            continue;
                        }
                        ReadInfo(card, reply, n, ping);
                        return;
                    }
                }
            }
            catch (SocketException) { } // Timeout or blocked UDP leaves this card without status.
        }

        // Consume bounded NUL-terminated strings. Remote text is display-only.
        private static string Field(byte[] data, int length, ref int pos)
        {
            int start = pos;
            while (pos < length && data[pos] != 0) pos++;
            if (pos >= length || pos - start > 512) throw new InvalidDataException();
            int count = pos++ - start;
            try { return Utf8.GetString(data, start, count); }
            catch (DecoderFallbackException) { return Encoding.GetEncoding(1251).GetString(data, start, count); }
        }

        private static string Label(string value, int max)
        {
            var result = new StringBuilder();
            foreach (char c in value)
            {
                if (result.Length >= max) break;
                if ((c >= '!' && c <= '~' && "<>&{}\\".IndexOf(c) < 0) ||
                    (c >= '\u0400' && c <= '\u04FF' && Char.IsLetter(c)) ||
                    (c >= '\u00C0' && c <= '\u024F' && Char.IsLetter(c))) result.Append(c);
                else if (result.Length > 0 && result[result.Length - 1] != ' ') result.Append(' ');
            }
            return result.ToString().TrimEnd();
        }

        internal static bool ReadInfo(ServerCard card, byte[] data, int length, int ping)
        {
            if (!Header(data, length)) return false;
            bool legacy = data[4] == 0x6D;
            if (!legacy && data[4] != 0x49) return false;
            try
            {
                int p = 5;
                if (legacy) Field(data, length, ref p); // Never use a reply-supplied address.
                else p++; // protocol
                string name = Label(Field(data, length, ref p), 64);
                string map = Label(Field(data, length, ref p), 40);
                Field(data, length, ref p); // folder
                Field(data, length, ref p); // description
                if (!legacy) p += 2; // app ID
                if (p + 7 > length) return false;
                int players = data[p++], capacity = data[p++], bots;
                if (legacy)
                {
                    p += 4; // protocol, server type, platform, password
                    int mod = data[p++];
                    if (mod > 1) return false;
                    if (mod == 1)
                    {
                        Field(data, length, ref p);
                        Field(data, length, ref p);
                        p += 11; // padding, version, size, type, DLL flag
                    }
                    if (p + 2 > length) return false;
                    p++; // VAC
                    bots = data[p];
                }
                else
                {
                    bots = data[p++];
                    p += 4; // server type, platform, password, VAC
                    Field(data, length, ref p); // version
                }
                if (capacity == 0 || players > capacity || bots > players) return false;
                card.Name = name;
                card.Map = map;
                card.Players = players - bots;
                card.Capacity = capacity;
                card.Ping = ping;
                card.Online = true;
                return true;
            }
            catch (InvalidDataException) { return false; }
        }
    }
}
