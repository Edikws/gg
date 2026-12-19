using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.IO;
using System.Net;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace TBClientLauncher
{
    internal sealed class LauncherWindow : Form
    {
        const int W=746, H=414, Horizon=218;
        readonly Options opt;
        readonly PlayerSession player;
        readonly Color accent=Rgb(255,126,33), text=Rgb(248,249,253), dim=Rgb(158,170,186);
        readonly Button closeButton, stopButton, retryButton;
        readonly System.Windows.Forms.Timer clock=new System.Windows.Forms.Timer();
        readonly float zoom;
        readonly Bitmap art;
        readonly Stopwatch watch=Stopwatch.StartNew();
        CancellationTokenSource cancel;
        string heading="Проверяем обновления", detail="Подключение к серверу TOP-BOOST.NET", revision="";
        double ratio=-1;
        bool running, closing, blocked, failed, offline, unpublished, dragging;
        Point grab;
        internal int Result=2;
        internal Process GameProcess;

        static Color Rgb(int r,int g,int b) { return Color.FromArgb(r,g,b); }
        int Px(int value) { return (int)Math.Round(value*zoom); }
        Rectangle Rect(int x,int y,int w,int h) { return new Rectangle(Px(x),Px(y),Px(w),Px(h)); }

        internal LauncherWindow(Options options,PlayerSession session)
        {
            opt=options; player=session;
            Text="TBClient 2.5.0  |  TOP-BOOST.NET";
            FormBorderStyle=FormBorderStyle.None;
            AutoScaleMode=AutoScaleMode.None;
            StartPosition=FormStartPosition.CenterScreen;
            DoubleBuffered=true;
            KeyPreview=true;
            BackColor=Rgb(14,18,25);
            ForeColor=text;
            Icon=System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath);
            using (var g=CreateGraphics())
            {
                Size size=Screen.FromControl(this).WorkingArea.Size;
                zoom=Math.Max(0.5f, Math.Min(g.DpiX/96f,Math.Min((size.Width-12f)/W,(size.Height-12f)/H)));
            }
            ClientSize=new Size(Px(W),Px(H));
            art=new Bitmap(Px(W),Px(Horizon));
            using (var g=Graphics.FromImage(art))
            {
                g.ScaleTransform(zoom,zoom);
                g.SmoothingMode=SmoothingMode.AntiAlias;
                g.TextRenderingHint=TextRenderingHint.AntiAliasGridFit;
                DrawHeader(g);
            }

            var mini=MakeButton("−",W-83,12,32,29,false);
            mini.AccessibleName="Свернуть";
            mini.Click+=delegate { WindowState=FormWindowState.Minimized; };
            closeButton=MakeButton("×",W-46,12,32,29,false);
            closeButton.AccessibleName="Закрыть";
            closeButton.Click+=delegate { Close(); };
            stopButton=MakeButton("Отмена",W-148,355,114,36,false);
            stopButton.Click+=delegate { Close(); };
            retryButton=MakeButton("Повторить",W-278,355,120,36,true);
            retryButton.Visible=false;
            retryButton.Click+=delegate { BeginCheck(); };
            clock.Interval=32;
            clock.Tick+=delegate { if (ratio<0 && WindowState!=FormWindowState.Minimized) Invalidate(Rect(31,317,W-62,15)); };
            Shown+=delegate { clock.Start(); BeginCheck(); };
            FormClosing+=OnClosingRequest;
            KeyDown+=delegate(object sender,KeyEventArgs e) {
                if (e.KeyCode==Keys.Escape) { e.Handled=true; Close(); }
            };
        }

        Button MakeButton(string label,int x,int y,int width,int height,bool primary)
        {
            var b=new Button { Text=label, AccessibleName=label, FlatStyle=FlatStyle.Flat, Cursor=Cursors.Hand,
                TabStop=y>50, Bounds=Rect(x,y,width,height),
                BackColor=primary?accent:Rgb(29,35,45), ForeColor=primary?BackColor:text,
                Font=new Font("Segoe UI",zoom*(y<50?19:13),FontStyle.Bold,GraphicsUnit.Pixel) };
            b.FlatAppearance.BorderSize=0;
            b.FlatAppearance.MouseOverBackColor=primary?Rgb(255,157,72):Rgb(52,61,75);
            Controls.Add(b);
            return b;
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            if (e.Button==MouseButtons.Left && e.Y<Px(Horizon))
            { grab=e.Location; dragging=true; Capture=true; }
        }
        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (dragging && Capture && e.Button==MouseButtons.Left)
                Location=new Point(Left+e.X-grab.X,Top+e.Y-grab.Y);
        }
        protected override void OnMouseUp(MouseEventArgs e)
        { dragging=false; Capture=false; base.OnMouseUp(e); }

        void OnClosingRequest(object sender,FormClosingEventArgs e)
        {
            if (!running || closing) return;
            e.Cancel=true;
            if (blocked || cancel==null || cancel.IsCancellationRequested) return;
            SetBlocked(true);
            ShowStatus("Отменяем запуск","Игра не запустится. Завершаем проверку файлов.",-1);
            cancel.Cancel();
        }

        void SetBlocked(bool value)
        {
            blocked=value;
            stopButton.Enabled=!value;
            closeButton.Enabled=!value;
        }

        void ShowStatus(string title,string info,double progress)
        {
            heading=title; detail=info; ratio=progress;
            AccessibleName=title+". "+info;
            Invalidate();
        }

        void Progress(string stage,string info,long done,long total)
        {
            if (stage=="install" && !opt.Probe) Program.CheckIdle();
            // Synchronous handoff prevents progress from overtaking the final state.
            Invoke((MethodInvoker)delegate {
                if (cancel.IsCancellationRequested) return;
                SetBlocked(stage=="recover" || stage=="install");
                switch (stage)
                {
                    case "recover": ShowStatus("Восстанавливаем файлы","Завершаем прерванное обновление",-1); break;
                    case "check": ShowStatus("Проверяем обновления","Подключение к серверу TOP-BOOST.NET",-1); break;
                    case "verify": ShowStatus("Проверяем файлы",info=="release.json"?"Проверка цифровой подписи":info,-1); break;
                    case "download":
                        double part=total>0?Math.Min(1.0,(double)done/total):0;
                        string status=String.Format("{0:0.0} из {1:0.0} МБ   ·   {2}",done/1048576.0,total/1048576.0,info);
                        ShowStatus("Загружаем обновление",status,part);
                        break;
                    case "install": ShowStatus("Устанавливаем обновление","Проверяем целостность файлов",-1); break;
                    case "current": revision=info; break;
                    case "unpublished": unpublished=true; offline=true; break;
                    case "offline": offline=true; break;
                }
            });
        }

        async void BeginCheck()
        {
            if (running) return;
            running=true; failed=offline=unpublished=false;
            retryButton.Visible=false;
            stopButton.Text="Отмена";
            SetBlocked(false);
            cancel=new CancellationTokenSource();
            var start=Stopwatch.StartNew();
            try
            {
                ShowStatus("Проверяем обновления","Подключение к серверу TOP-BOOST.NET",-1);
                int version=await Task.Run(delegate { return new PackUpdater(opt.Game,Progress,cancel.Token).Run(opt.Check); });
                revision=version.ToString();
                cancel.Token.ThrowIfCancellationRequested();
                SetBlocked(false);
                if (!opt.Probe && !File.Exists(Path.Combine(opt.Game,"cstrike.exe")))
                    throw new FileNotFoundException("В папке игры нет cstrike.exe. Проверь установку TBClient.");
                if (unpublished)
                    ShowStatus("Запускаем игру","Установлена ревизия "+revision+". В канале 2.5.0 пока нет доступного выпуска.",1);
                else if (offline)
                    ShowStatus("Обновление пропущено","Запускаем установленную версию. Повторим проверку при следующем запуске.",0);
                else
                    ShowStatus(opt.Check?"Версия актуальна":"Запускаем игру","TBClient 2.5.0   ·   Ревизия "+revision,1);
                if (opt.Check)
                {
                    Result=0;
                    if (opt.AutoClose) Finish();
                    else { stopButton.Text="Закрыть"; AcceptButton=stopButton; }
                    return;
                }
                int wait=offline?1600:Math.Max(460,1050-(int)start.ElapsedMilliseconds);
                await Task.Delay(wait,cancel.Token);
                cancel.Token.ThrowIfCancellationRequested();
                Program.CheckIdle();
                SetBlocked(true);
                player.Prepare(this);
                Program.CheckIdle();
                GameProcess=player.Start();
                if (GameProcess==null) throw new InvalidOperationException("Не удалось открыть cstrike.exe.");
                Result=0;
                Finish();
            }
            catch (OperationCanceledException) { Result=2; Finish(); }
            catch (Exception ex)
            {
                if (cancel.IsCancellationRequested) { Result=2; Finish(); return; }
                Result=ex is NoReleaseException ? 3 : 1; failed=true;
                if (opt.AutoClose) { Finish(); return; }
                SetBlocked(false);
                string message=ex.Message;
                if (ex is WebException)
                    message=message.Contains("404")?"Сервер не нашёл файл выпуска 2.5.0.":"Проверь подключение к интернету и повтори попытку.";
                ShowStatus("Не удалось завершить запуск",message.Replace('\r',' ').Replace('\n',' '),0);
                stopButton.Text="Закрыть";
                retryButton.Visible=true;
                AcceptButton=retryButton;
            }
            finally { running=false; cancel.Dispose(); cancel=null; }
        }

        void Finish() { closing=true; Close(); }
        protected override void Dispose(bool disposing)
        {
            if (disposing) { clock.Dispose(); if (art!=null) art.Dispose(); }
            base.Dispose(disposing);
        }

        static void Label(Graphics g,string s,int x,int y,int width,int height,float size,Color color,bool bold,bool right)
        {
            using (var face=new Font("Segoe UI",size,bold?FontStyle.Bold:FontStyle.Regular,GraphicsUnit.Pixel))
            using (var ink=new SolidBrush(color))
            using (var f=new StringFormat(StringFormatFlags.NoWrap))
            {
                f.Alignment=right?StringAlignment.Far:StringAlignment.Near;
                f.LineAlignment=StringAlignment.Center;
                f.Trimming=StringTrimming.EllipsisCharacter;
                g.DrawString(s,face,ink,new RectangleF(x,y,width,height),f);
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g=e.Graphics;
            if (art==null) return;
            g.DrawImageUnscaled(art,0,0);
            g.ScaleTransform(zoom,zoom);
            g.TextRenderingHint=TextRenderingHint.AntiAliasGridFit;
            g.SmoothingMode=SmoothingMode.AntiAlias;
            Color current=failed?Rgb(255,104,83):ratio>=1?Rgb(95,220,164):accent;
            Label(g,heading,31,238,W-158,38,23,text,true,false);
            Label(g,detail,32,276,W-62,26,14,dim,false,false);
            if (ratio>=0 && !failed && !offline)
                Label(g,Math.Floor(100*ratio)+"%",W-136,239,104,38,24,current,true,true);
            using (var track=new SolidBrush(Rgb(45,53,67))) g.FillRectangle(track,34,320,W-68,6);
            var state=g.Save();
            g.SetClip(new Rectangle(34,320,W-68,6));
            if (ratio<0)
            {
                int x=(int)((watch.ElapsedMilliseconds%1450)/1450.0*(W+130))-162;
                using (var b=new LinearGradientBrush(new Rectangle(x-1,320,185,6),Color.FromArgb(0,accent),accent,0f))
                    g.FillRectangle(b,x,320,182,6);
            }
            else if (ratio>0)
            {
                using (var b=new LinearGradientBrush(new Rectangle(33,320,W-66,6),ratio>=1?Rgb(52,160,134):Rgb(242,87,20),current,0f))
                    g.FillRectangle(b,34,320,(float)((W-68)*ratio),6);
            }
            g.Restore(state);
            using (var b=new SolidBrush(current)) g.FillEllipse(b,35,370,7,7);
            Label(g,"TBClient 2.5.0  ·  v"+Program.Version+(revision==""?"":"     /     Ревизия "+revision),50,356,395,34,13,dim,false,false);
            using (var pen=new Pen(Rgb(53,61,69))) g.DrawRectangle(pen,0,0,W-1,H-1);
        }

        void DrawHeader(Graphics g)
        {
            using (Stream file=Assembly.GetExecutingAssembly().GetManifestResourceStream("TBClient.Harbor"))
            {
                if (file==null) Harbor(g);
                else using (var image=Image.FromStream(file))
                {
                    float scale=Math.Max((float)W/image.Width,(float)Horizon/image.Height);
                    g.InterpolationMode=InterpolationMode.HighQualityBicubic;
                    g.DrawImage(image,(W-image.Width*scale)/2,(Horizon-image.Height*scale)*.33f,image.Width*scale,image.Height*scale);
                }
            }
            using (var shade=new LinearGradientBrush(new Rectangle(-2,0,W+4,Horizon),Color.Black,Color.Transparent,0f))
            {
                shade.InterpolationColors=new ColorBlend {
                    Colors=new[]{BackColor,Color.FromArgb(233,BackColor),Color.FromArgb(50,BackColor),Color.FromArgb(5,BackColor)},
                    Positions=new[]{0f,.34f,.66f,1f}
                };
                g.FillRectangle(shade,0,0,W,Horizon);
            }
            using (var shade=new LinearGradientBrush(new Rectangle(0,153,W,68),Color.FromArgb(0,BackColor),BackColor,90f))
                g.FillRectangle(shade,0,154,W,66);
            using (var logo=new Font("Arial",56,FontStyle.Bold|FontStyle.Italic,GraphicsUnit.Pixel))
            using (var fmt=(StringFormat)StringFormat.GenericTypographic.Clone())
            using (var orange=new SolidBrush(accent))
            using (var white=new SolidBrush(text))
            {
                g.DrawString("TB",logo,orange,32,72,fmt);
                float width=g.MeasureString("TB",logo,700,fmt).Width;
                g.DrawString("CLIENT",logo,white,32+width,72,fmt);
                g.FillRectangle(orange,36,156,36,3);
            }
            Label(g,"T O P - B O O S T . N E T",81,144,260,26,12,Rgb(207,214,222),true,false);
        }

        // Vector illustration for builds without a custom background. Draw once at the screen DPI.
        static void Harbor(Graphics g)
        {
            var rng=new Random(6616);
            using (var sky=new LinearGradientBrush(new Rectangle(0,-1,W,169),Rgb(24,27,43),Rgb(250,120,44),90f))
            {
                sky.InterpolationColors=new ColorBlend {
                    Colors=new[]{Rgb(25,28,43),Rgb(88,53,58),Rgb(211,86,38),Rgb(255,158,57)},
                    Positions=new[]{0f,.40f,.78f,1f}
                };
                g.FillRectangle(sky,0,0,W,167);
            }
            using (var path=new GraphicsPath())
            {
                path.AddEllipse(321,-80,446,416);
                using (var glow=new PathGradientBrush(path))
                {
                    glow.CenterColor=Color.FromArgb(226,255,169,53);
                    glow.SurroundColors=new[]{Color.FromArgb(0,254,79,23)};
                    g.FillPath(glow,path);
                }
            }
            for (int i=0;i<60;++i)
            {
                int x=rng.Next(260,W),y=rng.Next(4,118),w=rng.Next(34,159);
                using (var cloud=new SolidBrush(Color.FromArgb(rng.Next(6,30),y<85?Rgb(11,19,38):Rgb(255,194,108))))
                    g.FillEllipse(cloud,x,y,w,rng.Next(1,5));
            }
            for (int d=96;d>48;d-=4)
                using (var haze=new SolidBrush(Color.FromArgb(11,255,218,96))) g.FillEllipse(haze,544-d/2,124-d/2,d,d);
            using (var sun=new SolidBrush(Rgb(255,227,151)))g.FillEllipse(sun,521,101,46,46);

            for (int level=0;level<3;level++)
            {
                Color color=new[]{Rgb(166,80,47),Rgb(105,57,47),Rgb(45,35,39)}[level];
                using (var brush=new SolidBrush(color))
                using (var light=new SolidBrush(Rgb(245,155,79)))
                {
                    int x=135;
                    while(x<W)
                    {
                        int w=rng.Next(6,22+level*8);
                        int h=(int)(Math.Min(87,Math.Abs(x-548)*.43)*(1-.22*level))+rng.Next(3,22);
                        int top=156+level*4-h;
                        g.FillRectangle(brush,x,top,w,h+6);
                        if (w>16) g.FillRectangle(brush,x+3,top-4,6,5);
                        if (rng.Next(5)==0) g.FillRectangle(brush,x,top-13,1,14);
                        for (int j=top+5;j<158;j+=7)
                            for (int k=x+3;k<x+w-3;k+=6)
                                if (rng.Next(10)==1) g.FillRectangle(light,k,j,2,1);
                        x+=w;
                    }
                }
            }
            using (var water=new LinearGradientBrush(new Rectangle(0,164,W,57),Rgb(116,60,44),Rgb(19,25,38),90f))
                g.FillRectangle(water,0,165,W,56);
            for (int i=0;i<420;i++)
            {
                int y=rng.Next(166,218),x=rng.Next(325,W);
                bool reflection=Math.Abs(x-544)<rng.Next(15,38);
                using (var ripple=new Pen(Color.FromArgb(rng.Next(35,144),reflection?Rgb(255,164,55):Rgb(22,26,39)),1))
                    g.DrawLine(ripple,x,y,x+rng.Next(3,26),y);
            }
            DrawCrane(g,412,165,.72f,false,Rgb(61,39,40));
            DrawCrane(g,652,172,1.08f,true,Rgb(22,23,31));
            using (var pier=new SolidBrush(Rgb(17,22,31)))
            using (var wire=new Pen(pier,1))
            {
                g.FillRectangle(pier,595,170,170,6);
                for (int x=608;x<W;x+=26) g.FillRectangle(pier,x,172,4,26);
                for (int x=695;x<W;x+=36)
                {
                    g.FillRectangle(pier,x,136,34,34);
                    g.FillRectangle(pier,x-12,121,33,14);
                }
                g.FillRectangle(pier,706,78,4,65);
                g.FillRectangle(pier,700,84,16,2);
                g.DrawBezier(wire,707,83,676,104,633,115,583,109);
                g.DrawBezier(wire,707,81,731,100,747,100,764,98);
                g.FillRectangle(pier,581,106,3,52);
            }
            using (var pen=new Pen(Rgb(46,36,40),1.3f))
                for (int i=0;i<5;i++)
                {
                    int x=490+rng.Next(0,68),y=42+rng.Next(0,30);
                    g.DrawLines(pen,new[]{new Point(x-4,y-1),new Point(x,y+1),new Point(x+4,y-2)});
                }
        }

        static void DrawCrane(Graphics g,int x,int y,float scale,bool reverse,Color color)
        {
            var old=g.Save();
            g.TranslateTransform(x,y);
            g.ScaleTransform(reverse?-scale:scale,scale);
            using (var b=new SolidBrush(color))
            using (var frame=new Pen(color,2))
            using (var wire=new Pen(color,.9f))
            {
                g.DrawLine(frame,-17,0,-4,-61);g.DrawLine(frame,17,0,5,-61);
                g.DrawLine(frame,-10,0,5,-57);g.DrawLine(frame,9,0,-4,-54);
                g.FillRectangle(b,-23,-70,36,17);
                g.FillRectangle(b,3,-77,13,14);
                g.FillRectangle(b,-28,-65,8,10);
                g.DrawLine(frame,-13,-68,-9,-103);
                g.DrawLine(frame,6,-69,-9,-103);
                g.DrawLine(frame,-4,-65,73,-121);
                g.DrawLine(frame,12,-63,73,-121);
                g.DrawLine(wire,-9,-103,73,-121);
                g.DrawLine(wire,-26,-68,-9,-103);
                g.DrawLine(wire,71,-119,71,-76);
                g.DrawLine(wire,73,-119,73,-76);
                g.FillRectangle(b,69,-77,6,5);
                for (int j=0;j<10;j++)
                {
                    float t=j*.09f;
                    g.DrawLine(wire,-4+77*t,-65-56*t,12+61*t,-63-58*t);
                    g.DrawLine(wire,-4+77*(t+.09f),-65-56*(t+.09f),12+61*t,-63-58*t);
                }
            }
            g.Restore(old);
        }
    }
}
