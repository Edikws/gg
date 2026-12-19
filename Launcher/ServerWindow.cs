using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace TBClientLauncher
{
    internal sealed partial class LauncherWindow
    {
        const int MenuHeight = 622;
        SceneArt scenes;
        readonly ServerButton[] slots = new ServerButton[4];
        readonly System.Windows.Forms.Timer poll = new System.Windows.Forms.Timer { Interval = 30000 };
        CancellationTokenSource feed;
        Button refresh, quick;
        bool choosing, fetching, starting;
        string feedStatus = "";

        void ShowServers()
        {
            clock.Stop();
            scenes = new SceneArt();
            choosing = true;
            AccessibleName = "TBClient 2.4.0. Выбор сервера";
            stopButton.Visible = retryButton.Visible = false;
            ClientSize = new Size(Px(W), Px(MenuHeight));
            CenterToScreen();
            refresh = MakeButton("Обновить", W-133, 220, 101, 32, false);
            refresh.Click += delegate { RefreshServers(); };
            quick = MakeButton("Быстрая игра", W-194, 136, 162, 42, true);
            quick.Enabled=false;
            quick.Click += delegate {
                foreach (var slot in slots) {
                    var card=slot.Card;
                    if (card!=null && card.Online && card.Capacity>card.Players)
                    {
                        StartGame(card.Address);
                        return;
                    }
                }
            };
            var site=MakeButton("TOP-BOOST.NET", W-321, 78, 155, 36, false);
            var news=MakeButton("Telegram", W-156, 78, 124, 36, false);
            site.Click+=delegate { OpenSite("https://top-boost.net/"); };
            news.Click+=delegate { OpenSite("https://t.me/topboostnet"); };
            var play = MakeButton("Играть", W-187, 553, 155, 43, true);
            play.Click += delegate { StartGame(null); };
            var hud = MakeButton("Прицел, радар, меню", W-490, 553, 172, 43, false);
            hud.AccessibleName = "Прицел, радар и оформление меню";
            hud.Click += delegate {
                if (starting) return;
                try
                {
                    Program.CheckIdle();
                    using (var window = new HudWindow(opt.Game,scenes)) window.ShowDialog(this);
                }
                catch (Exception ex) { MessageBox.Show(this,ex.Message,"Настройки игры"); }
            };
            var edit = MakeButton("Профиль", W-309, 553, 111, 43, false);
            edit.Click += delegate {
                if (starting) return;
                try { player.EditProfile(this); }
                catch (Exception ex) { MessageBox.Show(this,ex.Message,"Профиль"); }
            };
            for (int i = 0; i < slots.Length; ++i)
            {
                var slot = new ServerButton(this, i);
                slot.Click += delegate { if (slot.Card != null) StartGame(slot.Card.Address); };
                Controls.Add(slot);
                slots[i] = slot;
            }
            feed = new CancellationTokenSource();
            poll.Tick += delegate { if (WindowState != FormWindowState.Minimized) RefreshServers(); };
            poll.Start();
            AcceptButton = play;
            play.Focus();
            RefreshServers();
            Invalidate();
        }

        void OpenSite(string address)
        {
            try { using (var browser=System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(address) { UseShellExecute=true })) {} }
            catch (Exception ex) { MessageBox.Show(this,ex.Message,"Не удалось открыть сайт"); }
        }

        void StartGame(string address)
        {
            if (starting || closing) return;
            starting = true;
            try
            {
                if (address != null)
                {
                    if (!ServerFeed.IsValidAddress(address)) return;
                    // Keep the selected numeric endpoint fixed while the dialog is open.
                    if (MessageBox.Show(this, "Подключиться к " + address +
                        "?\nВыбирай только доверенные серверы.", "TBClient 2.4.0",
                        MessageBoxButtons.YesNo, MessageBoxIcon.Question,
                        MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
                }
                Program.CheckIdle();
                player.Prepare(this);
                Program.CheckIdle();
                GameProcess = player.Start(address);
                if (GameProcess == null) throw new InvalidOperationException("Не удалось открыть cstrike.exe.");
                Result = 0;
                Finish();
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, ex.Message, "Не удалось запустить игру", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            finally { starting = false; }
        }

        async void RefreshServers()
        {
            if (fetching || feed == null || closing || starting) return;
            fetching = true;
            refresh.Enabled = false;
            feedStatus = "Обновляем данные…";
            Invalidate(Rect(260,217,345,39));
            var token = feed.Token;
            ServerCard[] cards;
            try { cards = await Task.Run(() => ServerFeed.Load(token),token); }
            catch (OperationCanceledException) { return; }
            catch (Exception) { cards = ServerFeed.Defaults(); }
            if (token.IsCancellationRequested || IsDisposed || closing) return;
            int online = 0;
            quick.Enabled = false;
            for (int i = 0; i < slots.Length; i++)
            {
                var card = i < cards.Length ? cards[i] : null;
                slots[i].UpdateCard(card);
                if (card != null && card.Online)
                {
                    online++;
                    if (card.Capacity>card.Players) quick.Enabled=true;
                }
            }
            feedStatus = online == 0 ? "Нет ответов от серверов" :
                "Ответили " + online + " из " + cards.Length + "   ·   " + DateTime.Now.ToString("HH:mm:ss");
            fetching = false;
            refresh.Enabled = true;
            Invalidate();
        }

        void StopServers()
        {
            if (scenes != null) { scenes.Dispose(); scenes = null; }
            if (feed == null) return;
            poll.Dispose();
            feed.Cancel();
            feed.Dispose();
            feed = null;
        }

        void PaintServers(Graphics g)
        {
            Label(g,"Серверы",30,213,205,42,24,text,true,false);
            Label(g,feedStatus,234,218,363,35,13,dim,false,true);
            using (var line = new Pen(Rgb(42,50,63))) g.DrawLine(line,32,535,W-32,535);
#if TB_MODERN_240
            Label(g,"TBClient 2.4.0   /   Modern",30,546,218,28,14,text,true,false);
#else
            Label(g,"TBClient 2.4.0   /   Меню "+revision,30,546,218,28,14,text,true,false);
#endif
            string state = unpublished ? "Установлено локально" :
                offline ? "Проверка пропущена" : "Обновления проверены";
            Label(g,state+"   ·   v"+Program.Version,30,575,218,25,12,dim,false,false);
            using (var pen = new Pen(Rgb(53,61,69))) g.DrawRectangle(pen,0,0,W-1,MenuHeight-1);
        }

        sealed class ServerButton : Button
        {
            readonly LauncherWindow owner;
            readonly int number;
            bool hover;
            internal ServerCard Card { get; private set; }

            internal ServerButton(LauncherWindow parent, int index)
            {
                owner = parent;
                number = index+1;
                FlatStyle = FlatStyle.Flat;
                FlatAppearance.BorderSize = 0;
                DoubleBuffered = true;
                Bounds = owner.Rect(32+347*(index%2),269+130*(index/2),335,118);
                UpdateCard(null);
            }

            internal void UpdateCard(ServerCard card)
            {
                Card = card;
                Enabled = card != null;
                Cursor = Enabled ? Cursors.Hand : Cursors.Default;
                AccessibleName = card == null ? "Сервер "+number :
                    "Подключиться "+card.Name+" "+card.Address+" "+card.Map+
                    (card.Online ? " "+card.Players+" из "+card.Capacity : " Нет ответа");
                Invalidate();
            }

            protected override void OnMouseEnter(EventArgs e) { base.OnMouseEnter(e); hover = true; Invalidate(); }
            protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hover = false; Invalidate(); }
            protected override void OnPaint(PaintEventArgs e)
            {
                Graphics g = e.Graphics;
                bool hot = Enabled && (hover || Focused);
                g.Clear(hot ? Rgb(36,43,55) : Rgb(23,29,39));
                g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.ScaleTransform(owner.zoom,owner.zoom);
                if (owner.scenes != null)
                {
                    var area = new Rectangle(1,1,333,116);
                    owner.scenes.Draw(g,SceneArt.Scene(Card==null ? null : Card.Map,number-1),area);
                    using (var wash = new LinearGradientBrush(area, Color.FromArgb(238,10,17,26),
                        Color.FromArgb(hot ? 80 : 125,10,17,26), 0f)) g.FillRectangle(wash,area);
                    using (var tint = new LinearGradientBrush(area, Color.FromArgb(105,10,17,26),
                        Color.FromArgb(205,10,17,26), 90f)) g.FillRectangle(tint,area);
                }
                using (var border = new Pen(hot ? owner.accent : Rgb(56,67,85)))
                    g.DrawRectangle(border,1,1,332,115);
                bool online = Card != null && Card.Online;
                Color state = online ? Rgb(88,214,160) : owner.dim;
                using (var dot = new SolidBrush(state)) g.FillEllipse(dot,16,20,7,7);
                string name = Card != null && Card.Name.Length>0 ? Card.Name : "Сервер 0"+number;
                Label(g,name,30,10,235,26,15,owner.text,true,false);
                if (Card == null)
                {
                    Label(g,owner.fetching ? "Получаем список…" : "Нет адреса",14,45,300,24,14,owner.dim,false,false);
                    return;
                }
                if (online) Label(g,Card.Players+"/"+Card.Capacity,262,10,58,26,14,state,true,true);
                Label(g,online ? (Card.Map.Length>0 ? Card.Map : "Карта неизвестна") : "Нет ответа",
                    14,43,219,24,14,online ? owner.text : owner.dim,false,false);
                if (online) Label(g,Card.Ping+" мс",232,43,88,24,13,owner.dim,false,true);
                Label(g,Card.Address,14,80,195,22,13,Rgb(204,214,225),false,false);
                Label(g,"Войти  →",210,79,109,24,14,owner.accent,true,true);
            }
        }
    }
}
