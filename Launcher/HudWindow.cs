using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Globalization;
using System.Windows.Forms;

namespace TBClientLauncher
{
    // All changes stay in memory until Save. The preview never contacts a server.
    internal sealed class HudWindow : Form
    {
        const int W=922, H=628, LeftX=24, RightX=479;
        static readonly Color BG=Color.FromArgb(14,18,25), Ink=Color.FromArgb(244,247,250),
            Muted=Color.FromArgb(164,179,196), PanelColor=Color.FromArgb(30,38,50),
            Line=Color.FromArgb(50,61,76);
        static readonly Color[] Themes={Color.FromArgb(255,143,40),Color.FromArgb(65,211,255),
            Color.FromArgb(104,232,163),Color.FromArgb(192,155,255)};
        static readonly Color[] Colors240={Color.FromArgb(50,250,50),Color.FromArgb(50,250,250),
            Color.FromArgb(50,50,250),Color.FromArgb(250,50,50),Color.FromArgb(250,250,50),Color.FromArgb(250,250,250)};
        readonly string game;
        readonly SceneArt scenes;
        readonly float scale;
        readonly int oldTheme, oldRadar;
        readonly bool oldCompact;
        HudSettings model;
        Button[] shapes, sizes, radar, styles, accents;
        Button rgb, save;
        TextBox code;
        CheckBox dynamicAim, translucent, compact, enabled;
        bool filling, moving;
        int scene=3, style;
        Color Theme { get { return Themes[model.Accent]; } }
        Color Aim { get { return Color.FromArgb(model.Red,model.Green,model.Blue); } }
        int P(int x) { return (int)Math.Round(x*scale); }
        Rectangle R(int x,int y,int w,int h) { return new Rectangle(P(x),P(y),P(w),P(h)); }

        public HudWindow(string game, SceneArt scenes)
        {
            this.game=game;
            this.scenes=scenes;
            model=HudSettings.Load(game);
            oldTheme=model.Accent;
            oldCompact=model.Compact;
            oldRadar=RadarStyle.Current(game);
            style=oldRadar<0 ? 0 : oldRadar;
            Text="TBClient 2.4.0   /   Прицел, радар и меню";
            ShowInTaskbar=false;
            StartPosition=FormStartPosition.CenterParent;
            FormBorderStyle=FormBorderStyle.FixedDialog;
            MaximizeBox=MinimizeBox=false;
            AutoScaleMode=AutoScaleMode.None;
            BackColor=BG;
            ForeColor=Ink;
            DoubleBuffered=true;
            using (var g=CreateGraphics()) {
                var space=Screen.FromControl(this).WorkingArea.Size;
                scale=Math.Max(.5f,Math.Min(g.DpiX/96f,Math.Min((space.Width-32f)/W,(space.Height-76f)/H)));
            }
            ClientSize=new Size(P(W),P(H));
            Font=new Font("Segoe UI",14*scale,FontStyle.Regular,GraphicsUnit.Pixel);

            var next=Btn("Сменить фон",LeftX+298,18,123,32);
            next.Click+=delegate { scene=(scene+1)%4; Invalidate(); };
            shapes=Row(new[]{"Крест","Т-образный","Круг","Точка"},RightX,60,419,
                delegate(int i) { model.Shape=i; Changed(); });
            sizes=Row(new[]{"Авто","Мини","Малый","Средний","Большой"},RightX,137,419,
                delegate(int i) { model.Size=i; Changed(); });
            string[] names={"Зелёный","Голубой","Синий","Красный","Жёлтый","Белый"};
            for(int i=0;i<Colors240.Length;i++)
            {
                int index=i;
                Button swatch=Btn("",RightX+40*i,216,32,30);
                swatch.AccessibleName=names[i];
                swatch.BackColor=Colors240[i];
                swatch.FlatAppearance.MouseOverBackColor=ControlPaint.Light(Colors240[i]);
                swatch.Click+=delegate { SetColor(Colors240[index]); };
            }
            rgb=Btn("",RightX+245,213,174,36);
            rgb.AccessibleName="Выбрать произвольный цвет RGB";
            rgb.Click+=delegate {
                using(var picker=new ColorDialog {Color=Aim,FullOpen=true,AnyColor=true}) {
                    if (picker.ShowDialog(this)==DialogResult.OK) SetColor(picker.Color);
                }
            };
            dynamicAim=Toggle("Динамический",RightX,261,192);
            translucent=Toggle("Полупрозрачный",RightX+207,261,210);
            dynamicAim.CheckedChanged+=delegate { if(!filling) { model.Dynamic=dynamicAim.Checked; Changed(); } };
            translucent.CheckedChanged+=delegate { if(!filling) { model.Translucent=translucent.Checked; Changed(); } };
            radar=Row(new[]{"Прозрачный","Сплошной","Выкл."},RightX,339,419,
                delegate(int i) { model.Radar=i; Changed(); });
            styles=Row(new[]{"Классика","Кольца","Сетка"},RightX,418,419,
                delegate(int i) { style=i; Invalidate(); Highlight(styles,i); });
            for(int i=0;i<styles.Length;i++) styles[i].Enabled=oldRadar>=0;
            accents=Row(new[]{"Огонь","Лёд","Мята","Сирень"},LeftX,366,421,
                delegate(int i) { model.Accent=i; RefreshControls(); });
            for(int i=0;i<accents.Length;i++) accents[i].ForeColor=Themes[i];
            compact=Toggle("Компактные строки меню",LeftX,414,400);
            compact.CheckedChanged+=delegate { if(!filling) { model.Compact=compact.Checked; Invalidate(); } };

            code=new TextBox {Bounds=R(LeftX,504,287,30),BackColor=PanelColor,ForeColor=Ink,
                MaxLength=64,BorderStyle=BorderStyle.FixedSingle,Font=new Font("Consolas",15*scale,FontStyle.Regular,GraphicsUnit.Pixel),
                AccessibleName="Код прицела и режима радара"};
            Controls.Add(code);
            var import=Btn("Применить код",LeftX+297,498,124,35);
            import.Click+=delegate {
                try {
                    HudSettings parsed=HudSettings.ParseCode(code.Text.Trim());
                    parsed.Accent=model.Accent; parsed.Compact=model.Compact;
                    model=parsed; RefreshControls();
                } catch (FormatException) {
                    MessageBox.Show(this,"Проверь код TB24. Настройки остались прежними.","Код не распознан");
                }
            };
            var copy=Btn("Копировать код",RightX,498,148,35);
            copy.Click+=delegate {
                code.Text=model.ShareCode(); code.SelectAll(); code.Focus();
                try { Clipboard.SetText(code.Text); copy.Text="Скопировано"; }
                catch(System.Runtime.InteropServices.ExternalException) {
                    MessageBox.Show(this,"Код выделен. Нажми Ctrl+C, чтобы скопировать.","Код прицела");
                }
            };
            code.TextChanged+=delegate { copy.Text="Копировать код"; };
            var reset=Btn("Сбросить оформление",RightX+157,498,262,35);
            reset.Click+=delegate {
                model.Accent=0; model.Compact=false; style=0;
                RefreshControls();
            };
            enabled=Toggle("Применять прицел и режим радара при запуске",LeftX,574,529);
            enabled.CheckedChanged+=delegate { if(!filling) model.Enabled=enabled.Checked; };
            var cancel=Btn("Отмена",W-293,568,111,42);
            cancel.DialogResult=DialogResult.Cancel;
            CancelButton=cancel;
            save=Btn("Сохранить",W-170,568,146,42);
            save.Click+=delegate { SaveChanges(); };
            code.Enter+=delegate { AcceptButton=import; };
            code.Leave+=delegate { AcceptButton=save; };
            code.KeyDown+=delegate(object sender,KeyEventArgs e) {
                if (e.KeyCode==Keys.Enter) { e.SuppressKeyPress=true; import.PerformClick(); }
            };
            AcceptButton=save;
            RefreshControls();
        }

        Button Btn(string caption,int x,int y,int width,int height)
        {
            var b=new Button { Text=caption,AccessibleName=caption,Bounds=R(x,y,width,height),
                UseVisualStyleBackColor=false,FlatStyle=FlatStyle.Flat,Cursor=Cursors.Hand,
                BackColor=PanelColor,ForeColor=Ink,Font=new Font("Segoe UI",13*scale,FontStyle.Bold,GraphicsUnit.Pixel) };
            b.FlatAppearance.BorderSize=1;
            b.FlatAppearance.BorderColor=Line;
            b.FlatAppearance.MouseOverBackColor=Color.FromArgb(45,55,70);
            Controls.Add(b);
            return b;
        }
        CheckBox Toggle(string title,int x,int y,int width)
        {
            var item=new CheckBox { Text=title,Bounds=R(x,y,width,30),ForeColor=Ink,BackColor=BG,Cursor=Cursors.Hand };
            Controls.Add(item);
            return item;
        }
        Button[] Row(string[] captions,int x,int y,int width,Action<int> onClick)
        {
            var group=new Button[captions.Length];
            for(int i=0;i<group.Length;i++)
            {
                int j=i;
                int step=(width+6)/group.Length;
                group[i]=Btn(captions[i],x+i*step,y,step-6,36);
                group[i].Click+=delegate { onClick(j); };
            }
            return group;
        }
        void Highlight(Button[] buttons,int selected)
        {
            for(int i=0;i<buttons.Length;i++)
            {
                var color=buttons==accents ? Themes[i] : Theme;
                buttons[i].FlatAppearance.BorderColor=i==selected ? color : Line;
                buttons[i].FlatAppearance.BorderSize=i==selected ? 2 : 1;
                buttons[i].BackColor=i==selected ? Color.FromArgb(41,50,64) : PanelColor;
                buttons[i].ForeColor=i==selected || buttons==accents ? color : Ink;
            }
        }
        void SetColor(Color c)
        {
            model.Red=c.R; model.Green=c.G; model.Blue=c.B;
            Changed();
        }
        void Changed() { model.Enabled=true; RefreshControls(); }
        void RefreshControls()
        {
            filling=true;
            try
            {
                dynamicAim.Checked=model.Dynamic; translucent.Checked=model.Translucent;
                compact.Checked=model.Compact; enabled.Checked=model.Enabled;
                Highlight(shapes,model.Shape); Highlight(sizes,model.Size); Highlight(radar,model.Radar);
                Highlight(accents,model.Accent); Highlight(styles,style);
                rgb.Text=String.Format(CultureInfo.InvariantCulture,"RGB   {0}  {1}  {2}",model.Red,model.Green,model.Blue);
                rgb.FlatAppearance.BorderColor=Aim;
                rgb.FlatAppearance.BorderSize=3;
                save.BackColor=save.FlatAppearance.BorderColor=Theme;
                save.FlatAppearance.MouseOverBackColor=ControlPaint.Light(Theme);
                save.ForeColor=BG;
                code.Text=model.ShareCode();
            }
            finally { filling=false; }
            Invalidate();
        }
        void SaveChanges()
        {
            bool themeDone=false, radarDone=false;
            try
            {
                Program.CheckIdle();
                new PackTrust(game);
                if(model.Accent!=oldTheme || model.Compact!=oldCompact)
                {
                    if(model.Accent==0 && !model.Compact) MenuStyle.Restore(game);
                    else MenuStyle.Apply(game,model.Accent,model.Compact);
                    themeDone=true;
                }
                if(oldRadar>=0 && style!=oldRadar) { RadarStyle.Apply(game,style); radarDone=true; }
                model.Save(game);
            }
            catch(Exception ex)
            {
                string msg=ex.Message;
                if(radarDone) {
                    try { RadarStyle.Apply(game,oldRadar); }
                    catch(Exception undo) { msg+="\nРадар. "+undo.Message; }
                }
                if(themeDone) {
                    try { MenuStyle.Apply(game,oldTheme,oldCompact); }
                    catch(Exception undo) { msg+="\nМеню. "+undo.Message; }
                }
                MessageBox.Show(this,msg,"Не удалось сохранить настройки",MessageBoxButtons.OK,MessageBoxIcon.Warning);
                return;
            }
            DialogResult=DialogResult.OK;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            bool now=R(24,62,421,213).Contains(e.Location);
            if (now!=moving) { moving=now; Invalidate(); }
        }
        protected override void OnMouseLeave(EventArgs e)
        {
            base.OnMouseLeave(e); moving=false; Invalidate();
        }
        static void Caption(Graphics g,string s,int x,int y,Color color,float size,bool bold)
        {
            using(var f=new Font("Segoe UI",size,bold ? FontStyle.Bold : FontStyle.Regular,GraphicsUnit.Pixel))
            using(var brush=new SolidBrush(color)) g.DrawString(s,f,brush,x,y);
        }
        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            if(model==null || scenes==null || scale<=0) return;
            var g=e.Graphics;
            g.ScaleTransform(scale,scale);
            g.TextRenderingHint=TextRenderingHint.AntiAliasGridFit;
            g.SmoothingMode=SmoothingMode.AntiAlias;
            Caption(g,"Предпросмотр",22,16,Ink,23,true);
            var rect=new Rectangle(24,62,421,213);
            scenes.Draw(g,scene,rect);
            using(var p=new Pen(Line)) {
                g.DrawRectangle(p,rect);
                g.DrawLine(p,462,24,462,450);
                g.DrawLine(p,24,463,W-24,463);
                g.DrawLine(p,24,550,W-24,550);
            }
            DrawRadar(g);
            DrawCrosshair(g);
            Caption(g,model.Shape==3 ? "В игре точка всегда занимает 3 × 3 пикселя." : model.Dynamic ? "Наведи мышь на фон, чтобы увидеть разброс." :
                "Размер в игре зависит от разрешения и оружия.",22,284,Muted,13,false);
            Caption(g,"Меню игры",22,322,Ink,19,true);
            Caption(g,model.Compact ? "24 px" : "32 px",393,328,Theme,13,true);
            Caption(g,"Форма прицела",RightX-2,20,Ink,19,true);
            Caption(g,"Размер",RightX-2,109,Muted,14,true);
            Caption(g,"Цвет",RightX-2,184,Muted,14,true);
            Caption(g,"Классический радар",RightX-2,301,Ink,19,true);
            Caption(g,oldRadar<0 ? "Для этого HUD доступна только родная текстура" : "Оформление радара",
                RightX-2,389,Muted,14,true);
            Caption(g,"Код прицела и режима радара",22,470,Muted,13,true);
        }

        void DrawCrosshair(Graphics g)
        {
            const int x=234,y=168;
            int extent=new[]{9,5,8,11,14}[model.Size];
            int gap=extent/2+2+(model.Dynamic && moving ? 5 : 0);
            var prior=g.SmoothingMode;
            g.SmoothingMode=SmoothingMode.None;
            using(var pen=new Pen(Color.FromArgb(model.Translucent ? 155 : 255,Aim),2))
            {
                if (model.Shape<2) {
                    g.DrawLine(pen,x-gap-extent,y,x-gap,y);
                    g.DrawLine(pen,x+gap,y,x+gap+extent,y);
                    if(model.Shape==0) g.DrawLine(pen,x,y-gap-extent,x,y-gap);
                    g.DrawLine(pen,x,y+gap,x,y+gap+extent);
                } else if(model.Shape==2) {
                    g.SmoothingMode=SmoothingMode.AntiAlias;
                    int r=gap+extent/2;
                    g.DrawEllipse(pen,x-r,y-r,r*2,r*2);
                }
                if(model.Shape==3) using(var brush=new SolidBrush(pen.Color)) g.FillRectangle(brush,x-1,y-1,3,3);
            }
            g.SmoothingMode=prior;
        }

        void DrawRadar(Graphics g)
        {
            if (model.Radar==2) return;
            const int x=75, y=113, r=36;
            bool square=style==2;
            var box=new Rectangle(x-r,y-r,2*r,2*r);
            using(var bg=new SolidBrush(Color.FromArgb(model.Radar==0 ? 97 : 234,12,24,21)))
            using(var edge=new Pen(Color.FromArgb(178,126,222,152)))
            using(var thin=new Pen(Color.FromArgb(127,140,211,170)))
            {
                if(square) {
                    g.FillRectangle(bg,box); g.DrawRectangle(edge,box);
                    for(int i=-24;i<=24;i+=12) {
                        g.DrawLine(thin,x+i,y-r,x+i,y+r); g.DrawLine(thin,x-r,y+i,x+r,y+i);
                    }
                } else {
                    g.FillEllipse(bg,box); g.DrawEllipse(edge,box);
                    if(style==1) for(int i=12;i<r;i+=12) g.DrawEllipse(thin,x-i,y-i,i*2,i*2);
                }
                g.DrawLine(edge,x-r,y,x+r,y); g.DrawLine(edge,x,y-r,x,y+r);
                g.FillPolygon(Brushes.White,new[]{new Point(x,y-5),new Point(x-4,y+4),new Point(x,y+2),new Point(x+4,y+4)});
                g.FillRectangle(Brushes.LightGreen,x-16,y-22,4,4);
                g.FillRectangle(Brushes.LightGreen,x+12,y-8,4,4);
            }
        }
    }
}
