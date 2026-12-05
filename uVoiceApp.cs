// uVoice desktop app
// Copyright (c) 2026 NJ Landman
// MIT License

using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace uVoice
{
    enum ServiceState { Stopped, Loading, Running }

    enum CloseChoice { Cancel, StopAndQuit, LeaveRunning, HideToTray }

    static class Palette
    {
        public static readonly Color Navy = ColorTranslator.FromHtml("#123A5A");
        public static readonly Color Teal = ColorTranslator.FromHtml("#1E9A8A");
        public static readonly Color Sun = ColorTranslator.FromHtml("#F0A23B");
        public static readonly Color Paper = ColorTranslator.FromHtml("#FFFCF7");
        public static readonly Color Ink = ColorTranslator.FromHtml("#1A2A36");
        public static readonly Color Muted = ColorTranslator.FromHtml("#5B6B75");
        public static readonly Color Line = ColorTranslator.FromHtml("#D9E0E4");
        public static readonly Color Green = ColorTranslator.FromHtml("#2F9E62");
        public static readonly Color Grey = ColorTranslator.FromHtml("#9AA3A8");
        public static readonly Color White = Color.White;
    }

    static class Program
    {
        const string MutexName = "Local\\uVoiceApp-NJLandman";
        public static string StartFile = "";

        [STAThread]
        static void Main()
        {
            string[] args = Environment.GetCommandLineArgs();
            for (int i = 1; i < args.Length; i++)
            {
                if (args[i] == "--file" && i + 1 < args.Length)
                    StartFile = args[i + 1];
            }
            bool created;
            using (var mutex = new Mutex(true, MutexName, out created))
            {
                if (!created)
                {
                    Native.ShowExistingWindow("uVoice");
                    return;
                }
                try { Native.SetProcessDPIAware(); } catch { }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new MainForm());
            }
        }
    }

    static class Native
    {
        public const int SW_RESTORE = 9;
        public const int WM_CLOSE = 0x0010;

        [DllImport("user32.dll")]
        public static extern bool SetForegroundWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);

        [DllImport("user32.dll")]
        public static extern bool IsIconic(IntPtr hWnd);

        [DllImport("winmm.dll", CharSet = CharSet.Auto)]
        public static extern int mciSendString(string command, StringBuilder returnString, int returnLength, IntPtr hwndCallback);

        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        public static void ShowExistingWindow(string title)
        {
            IntPtr h = FindWindow(null, title);
            if (h == IntPtr.Zero) return;
            if (IsIconic(h)) ShowWindow(h, SW_RESTORE);
            SetForegroundWindow(h);
        }
    }

    sealed class MainForm : Form
    {
        readonly string _root;
        readonly string _iconPath;
        readonly string _sealPath;
        readonly string _token;
        ServiceState _state = ServiceState.Stopped;
        bool _allowClose;
        bool _recording;
        string _recordPath;
        NotifyIcon _tray;

        Panel _header;
        Panel _rule;
        Label _title;
        Label _sub;
        PictureBox _sealPic;
        Panel _light;
        Label _lblStatus;
        Button _btnToggle;
        Label _lblTest;
        TextBox _txtFile;
        Button _btnChoose;
        Button _btnRecord;
        Button _btnTranscribe;
        Label _lblTranscript;
        TextBox _txtResult;
        Button _btnCopy;
        Label _lblTime;
        Label _lblHint;
        Label _lblFoot;
        System.Windows.Forms.Timer _poll;

        public MainForm()
        {
            _root = Path.GetDirectoryName(Application.ExecutablePath);
            _iconPath = Path.Combine(_root, "uVoice.ico");
            _sealPath = Path.Combine(_root, "brand", "seal-header.png");
            if (!File.Exists(_sealPath))
                _sealPath = Path.Combine(_root, "brand", "seal-light-256.png");
            _token = ReadConfigToken();

            Text = "uVoice";
            Name = "uVoiceMain";
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            MinimizeBox = true;
            AutoScaleMode = AutoScaleMode.None;
            ClientSize = new Size(600, 660);
            BackColor = Palette.Paper;
            ForeColor = Palette.Ink;
            Font = new Font("Segoe UI", 9.5f, FontStyle.Regular);
            MinimumSize = new Size(616, 699);

            if (File.Exists(_iconPath))
            {
                try { Icon = new Icon(_iconPath); }
                catch { }
            }

            BuildUi();
            if (!string.IsNullOrEmpty(Program.StartFile) && File.Exists(Program.StartFile))
                _txtFile.Text = Program.StartFile;
            BuildTray();
            AllowDrop = true;
            DragEnter += OnDragEnter;
            DragDrop += OnDragDrop;

            _poll = new System.Windows.Forms.Timer();
            _poll.Interval = 1000;
            _poll.Tick += delegate { RefreshStatus(false); };
            Shown += delegate {
                LayoutHeader();
                ClientSize = new Size(600, Math.Max(660, _lblFoot.Bottom + 20));
                RefreshStatus(true);
                _poll.Start();
            };
            FormClosing += OnClosing;
        }

        string ReadConfigToken()
        {
            try
            {
                string path = Path.Combine(_root, "uvoice.json");
                if (!File.Exists(path)) return "";
                string json = File.ReadAllText(path);
                return Json.GetString(json, "token") ?? "";
            }
            catch { return ""; }
        }

        void BuildUi()
        {
            _header = new Panel();
            _header.Location = new Point(0, 0);
            _header.Size = new Size(ClientSize.Width, 120);
            _header.BackColor = Palette.Paper;
            _header.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            Controls.Add(_header);

            _title = new Label();
            _title.Text = "uVoice";
            _title.Font = new Font("Segoe UI Semibold", 22f, FontStyle.Bold);
            _title.ForeColor = Palette.Navy;
            _title.BackColor = Color.Transparent;
            _title.AutoSize = true;
            _title.Location = new Point(22, 12);
            _header.Controls.Add(_title);

            _sub = new Label();
            _sub.Text = "NJ Landman";
            _sub.Font = new Font("Segoe UI", 10f, FontStyle.Regular);
            _sub.ForeColor = Palette.Teal;
            _sub.BackColor = Color.Transparent;
            _sub.AutoSize = true;
            _header.Controls.Add(_sub);

            if (File.Exists(_sealPath))
            {
                _sealPic = new PictureBox();
                _sealPic.Image = Image.FromFile(_sealPath);
                _sealPic.SizeMode = PictureBoxSizeMode.Zoom;
                _sealPic.Size = new Size(64, 64);
                _sealPic.Anchor = AnchorStyles.Top | AnchorStyles.Right;
                _sealPic.BackColor = Color.Transparent;
                _header.Controls.Add(_sealPic);
            }

            _rule = new Panel();
            _rule.BackColor = Palette.Teal;
            _rule.Size = new Size(ClientSize.Width, 3);
            _rule.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            Controls.Add(_rule);

            _light = new Panel();
            _light.Size = new Size(16, 16);
            _light.Location = new Point(28, 110);
            _light.BackColor = Color.Transparent;
            _light.Paint += PaintLight;
            Controls.Add(_light);

            _lblStatus = new Label();
            _lblStatus.Name = "Status";
            _lblStatus.Text = "Stopped";
            _lblStatus.Font = new Font("Segoe UI Semibold", 11f, FontStyle.Bold);
            _lblStatus.ForeColor = Palette.Muted;
            _lblStatus.Location = new Point(50, 106);
            _lblStatus.AutoSize = true;
            Controls.Add(_lblStatus);

            _btnToggle = MakeButton("Start", Palette.Teal, Palette.White);
            _btnToggle.Name = "StartStop";
            _btnToggle.AccessibleName = "StartStop";
            _btnToggle.Size = new Size(120, 34);
            _btnToggle.Location = new Point(ClientSize.Width - 120 - 22, 100);
            _btnToggle.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            _btnToggle.Click += OnToggle;
            Controls.Add(_btnToggle);

            _lblTest = new Label();
            _lblTest.Text = "Test a clip";
            _lblTest.Font = new Font("Segoe UI Semibold", 10.5f, FontStyle.Bold);
            _lblTest.ForeColor = Palette.Navy;
            _lblTest.Location = new Point(22, 150);
            _lblTest.AutoSize = true;
            Controls.Add(_lblTest);

            _txtFile = new TextBox();
            _txtFile.Name = "FilePath";
            _txtFile.AccessibleName = "FilePath";
            _txtFile.Location = new Point(24, 178);
            _txtFile.Size = new Size(380, 28);
            _txtFile.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            _txtFile.Font = new Font("Segoe UI", 9f);
            _txtFile.AllowDrop = true;
            _txtFile.DragEnter += OnDragEnter;
            _txtFile.DragDrop += OnDragDrop;
            Controls.Add(_txtFile);

            _btnChoose = MakeButton("Choose file", Palette.Navy, Palette.White);
            _btnChoose.Name = "ChooseFile";
            _btnChoose.AccessibleName = "ChooseFile";
            _btnChoose.Size = new Size(118, 28);
            _btnChoose.Location = new Point(ClientSize.Width - 118 - 22, 177);
            _btnChoose.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            _btnChoose.Click += OnChoose;
            Controls.Add(_btnChoose);

            _lblHint = new Label();
            _lblHint.Text = "Drop a WAV or MP3 here, or record from the microphone.";
            _lblHint.ForeColor = Palette.Muted;
            _lblHint.Location = new Point(24, 212);
            _lblHint.AutoSize = true;
            Controls.Add(_lblHint);

            _btnRecord = MakeButton("Record", Palette.Navy, Palette.White);
            _btnRecord.Name = "Record";
            _btnRecord.AccessibleName = "Record";
            _btnRecord.Size = new Size(120, 34);
            _btnRecord.Location = new Point(24, 236);
            _btnRecord.Click += OnRecord;
            Controls.Add(_btnRecord);

            _btnTranscribe = MakeButton("Transcribe", Palette.Teal, Palette.White);
            _btnTranscribe.Name = "Transcribe";
            _btnTranscribe.AccessibleName = "Transcribe";
            _btnTranscribe.Size = new Size(140, 34);
            _btnTranscribe.Location = new Point(ClientSize.Width - 140 - 22, 236);
            _btnTranscribe.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            _btnTranscribe.Click += OnTranscribe;
            Controls.Add(_btnTranscribe);

            _lblTranscript = new Label();
            _lblTranscript.Text = "Transcript";
            _lblTranscript.Font = new Font("Segoe UI Semibold", 10.5f, FontStyle.Bold);
            _lblTranscript.ForeColor = Palette.Navy;
            _lblTranscript.Location = new Point(22, 288);
            _lblTranscript.AutoSize = true;
            Controls.Add(_lblTranscript);

            _btnCopy = MakeButton("Copy", Palette.Navy, Palette.White);
            _btnCopy.Name = "Copy";
            _btnCopy.AccessibleName = "Copy";
            _btnCopy.Size = new Size(90, 28);
            _btnCopy.Location = new Point(ClientSize.Width - 90 - 22, 282);
            _btnCopy.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            _btnCopy.Click += OnCopy;
            Controls.Add(_btnCopy);

            _txtResult = new TextBox();
            _txtResult.Name = "Transcript";
            _txtResult.AccessibleName = "Transcript";
            _txtResult.Multiline = true;
            _txtResult.ReadOnly = true;
            _txtResult.ScrollBars = ScrollBars.Vertical;
            _txtResult.Location = new Point(24, 318);
            _txtResult.Size = new Size(ClientSize.Width - 48, 210);
            _txtResult.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Bottom;
            _txtResult.BackColor = Color.White;
            _txtResult.ForeColor = Palette.Ink;
            _txtResult.BorderStyle = BorderStyle.FixedSingle;
            _txtResult.Font = new Font("Segoe UI", 10.5f);
            Controls.Add(_txtResult);

            _lblTime = new Label();
            _lblTime.Name = "Timing";
            _lblTime.Text = "";
            _lblTime.ForeColor = Palette.Muted;
            _lblTime.Location = new Point(24, 536);
            _lblTime.AutoSize = true;
            _lblTime.Anchor = AnchorStyles.Bottom | AnchorStyles.Left;
            Controls.Add(_lblTime);

            _lblFoot = new Label();
            _lblFoot.Text = "Listens only on 127.0.0.1";
            _lblFoot.ForeColor = Palette.Muted;
            _lblFoot.Location = new Point(24, 582);
            _lblFoot.AutoSize = true;
            _lblFoot.Anchor = AnchorStyles.Bottom | AnchorStyles.Left;
            Controls.Add(_lblFoot);

            LayoutHeader();
        }

        void LayoutHeader()
        {
            _title.AutoSize = true;
            _title.Location = new Point(22, 12);
            int titleBottom = _title.Top + _title.PreferredSize.Height;
            _sub.AutoSize = true;
            _sub.Location = new Point(24, titleBottom + 6);
            int bottom = _sub.Top + _sub.PreferredSize.Height;
            if (_sealPic != null)
            {
                int sealTop = 12;
                int blockHeight = bottom - 12;
                if (blockHeight > _sealPic.Height)
                    sealTop = 12 + (blockHeight - _sealPic.Height) / 2;
                _sealPic.Location = new Point(_header.ClientSize.Width - _sealPic.Width - 20, sealTop);
                bottom = Math.Max(bottom, _sealPic.Bottom);
            }
            _header.Height = bottom + 14;
            _rule.Location = new Point(0, _header.Bottom);
            _rule.Width = ClientSize.Width;

            int statusTop = _rule.Bottom + 16;
            _light.Top = statusTop + 4;
            _lblStatus.Top = statusTop;
            _btnToggle.Top = statusTop - 6;

            int testTop = _btnToggle.Bottom + 16;
            int dy = testTop - _lblTest.Top;
            if (dy != 0)
            {
                _lblTest.Top += dy;
                _txtFile.Top += dy;
                _btnChoose.Top += dy;
                _lblHint.Top += dy;
                _btnRecord.Top += dy;
                _btnTranscribe.Top += dy;
                _lblTranscript.Top += dy;
                _btnCopy.Top += dy;
                _txtResult.Top += dy;
                _txtResult.Height = Math.Max(120, _lblTime.Top + dy - 16 - _txtResult.Top);
                _lblTime.Top += dy;
                _lblFoot.Anchor = AnchorStyles.Top | AnchorStyles.Left;
                _lblFoot.Top += dy;
            }
        }

        Button MakeButton(string text, Color back, Color fore)
        {
            var b = new Button();
            b.Text = text;
            b.FlatStyle = FlatStyle.Flat;
            b.FlatAppearance.BorderSize = 0;
            b.BackColor = back;
            b.ForeColor = fore;
            b.Font = new Font("Segoe UI Semibold", 9.5f, FontStyle.Bold);
            b.Cursor = Cursors.Hand;
            b.TabStop = true;
            return b;
        }

        void BuildTray()
        {
            _tray = new NotifyIcon();
            _tray.Text = "uVoice";
            if (File.Exists(_iconPath))
            {
                try { _tray.Icon = new Icon(_iconPath); }
                catch { _tray.Icon = SystemIcons.Application; }
            }
            else _tray.Icon = SystemIcons.Application;
            _tray.Visible = false;
            _tray.DoubleClick += delegate { RestoreFromTray(); };
            var menu = new ContextMenu();
            menu.MenuItems.Add("Open", delegate { RestoreFromTray(); });
            menu.MenuItems.Add("Start", delegate { StartService(); });
            menu.MenuItems.Add("Stop", delegate { StopService(); });
            menu.MenuItems.Add("-");
            menu.MenuItems.Add("Quit", delegate { QuitFromTray(); });
            _tray.ContextMenu = menu;
        }

        void RestoreFromTray()
        {
            Show();
            WindowState = FormWindowState.Normal;
            Native.SetForegroundWindow(Handle);
            _tray.Visible = false;
        }

        void QuitFromTray()
        {
            if (_state != ServiceState.Stopped)
                StopService();
            _allowClose = true;
            Close();
        }

        void PaintLight(object sender, PaintEventArgs e)
        {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Color c = Palette.Grey;
            if (_state == ServiceState.Loading) c = Palette.Sun;
            else if (_state == ServiceState.Running) c = Palette.Green;
            using (var br = new SolidBrush(c))
                e.Graphics.FillEllipse(br, 1, 1, 13, 13);
            using (var p = new Pen(Color.FromArgb(40, Palette.Navy), 1))
                e.Graphics.DrawEllipse(p, 1, 1, 13, 13);
        }

        void ApplyState(ServiceState state)
        {
            _state = state;
            if (state == ServiceState.Running)
            {
                _lblStatus.Text = "Running";
                _lblStatus.ForeColor = Palette.Green;
                _btnToggle.Text = "Stop";
                _btnToggle.BackColor = Palette.Navy;
            }
            else if (state == ServiceState.Loading)
            {
                _lblStatus.Text = "Loading";
                _lblStatus.ForeColor = Palette.Sun;
                _btnToggle.Text = "Stop";
                _btnToggle.BackColor = Palette.Navy;
            }
            else
            {
                _lblStatus.Text = "Stopped";
                _lblStatus.ForeColor = Palette.Muted;
                _btnToggle.Text = "Start";
                _btnToggle.BackColor = Palette.Teal;
            }
            _light.Invalidate();
        }

        void RefreshStatus(bool force)
        {
            ThreadPool.QueueUserWorkItem(delegate
            {
                ServiceState s = QueryHealth();
                if (IsDisposed) return;
                try
                {
                    BeginInvoke(new Action(delegate { if (!IsDisposed) ApplyState(s); }));
                }
                catch (ObjectDisposedException) { }
            });
        }

        ServiceState QueryHealth()
        {
            try
            {
                var req = (HttpWebRequest)WebRequest.Create("http://127.0.0.1:8765/health");
                req.Timeout = 800;
                req.ReadWriteTimeout = 800;
                req.KeepAlive = false;
                req.Proxy = null;
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream()))
                {
                    string body = sr.ReadToEnd();
                    if (resp.StatusCode == HttpStatusCode.OK && body.IndexOf("ok") >= 0)
                        return ServiceState.Running;
                    return ServiceState.Loading;
                }
            }
            catch (WebException ex)
            {
                try
                {
                    var resp = ex.Response as HttpWebResponse;
                    if (resp != null && (int)resp.StatusCode == 503)
                        return ServiceState.Loading;
                }
                catch { }
                return ServiceState.Stopped;
            }
            catch
            {
                return ServiceState.Stopped;
            }
        }

        void OnToggle(object sender, EventArgs e)
        {
            if (_state == ServiceState.Stopped) StartService();
            else StopService();
        }

        void StartService()
        {
            RunBat("start-uvoice.bat");
            ApplyState(ServiceState.Loading);
        }

        void StopService()
        {
            RunBat("stop-uvoice.bat");
            ApplyState(ServiceState.Stopped);
        }

        void RunBat(string name)
        {
            try
            {
                var psi = new ProcessStartInfo();
                psi.FileName = Path.Combine(_root, name);
                psi.WorkingDirectory = _root;
                psi.UseShellExecute = true;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                Process.Start(psi);
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "Could not run " + name + ".\n" + ex.Message, "uVoice",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        void OnChoose(object sender, EventArgs e)
        {
            using (var dlg = new OpenFileDialog())
            {
                dlg.Title = "Choose a WAV or MP3 file";
                dlg.Filter = "Audio files (*.wav;*.mp3)|*.wav;*.mp3|WAV (*.wav)|*.wav|MP3 (*.mp3)|*.mp3";
                dlg.CheckFileExists = true;
                if (dlg.ShowDialog(this) == DialogResult.OK)
                    _txtFile.Text = dlg.FileName;
            }
        }

        void OnDragEnter(object sender, DragEventArgs e)
        {
            if (e.Data.GetDataPresent(DataFormats.FileDrop) && FirstAudioFile(e) != null)
                e.Effect = DragDropEffects.Copy;
            else
                e.Effect = DragDropEffects.None;
        }

        void OnDragDrop(object sender, DragEventArgs e)
        {
            string path = FirstAudioFile(e);
            if (path != null) _txtFile.Text = path;
        }

        static string FirstAudioFile(DragEventArgs e)
        {
            var files = e.Data.GetData(DataFormats.FileDrop) as string[];
            if (files == null) return null;
            foreach (string f in files)
            {
                string ext = Path.GetExtension(f).ToLowerInvariant();
                if (ext == ".wav" || ext == ".mp3") return f;
            }
            return null;
        }

        void OnRecord(object sender, EventArgs e)
        {
            if (_recording)
            {
                StopRecording();
                return;
            }
            try
            {
                string tmp = Path.Combine(_root, "tmp");
                Directory.CreateDirectory(tmp);
                _recordPath = Path.Combine(tmp, "uvoice-rec-" + Guid.NewGuid().ToString("N") + ".wav");
                Native.mciSendString("close uvocrec", null, 0, IntPtr.Zero);
                int r = Native.mciSendString("open new type waveaudio alias uvocrec", null, 0, IntPtr.Zero);
                if (r != 0) throw new Exception("Could not open the microphone.");
                Native.mciSendString("set uvocrec bitspersample 16 samplespersec 16000 channels 1", null, 0, IntPtr.Zero);
                r = Native.mciSendString("record uvocrec", null, 0, IntPtr.Zero);
                if (r != 0)
                {
                    Native.mciSendString("close uvocrec", null, 0, IntPtr.Zero);
                    throw new Exception("Could not start recording.");
                }
                _recording = true;
                _btnRecord.Text = "Stop rec";
                _btnRecord.BackColor = Palette.Sun;
                _btnRecord.ForeColor = Palette.Navy;
                _lblHint.Text = "Recording... click Stop rec when you are done.";
            }
            catch (Exception ex)
            {
                _recording = false;
                MessageBox.Show(this, ex.Message, "uVoice", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        void StopRecording()
        {
            try
            {
                Native.mciSendString("stop uvocrec", null, 0, IntPtr.Zero);
                Native.mciSendString("save uvocrec \"" + _recordPath + "\"", null, 0, IntPtr.Zero);
                Native.mciSendString("close uvocrec", null, 0, IntPtr.Zero);
                _recording = false;
                _btnRecord.Text = "Record";
                _btnRecord.BackColor = Palette.Navy;
                _btnRecord.ForeColor = Palette.White;
                _lblHint.Text = "Drop a WAV or MP3 here, or record from the microphone.";
                if (File.Exists(_recordPath))
                {
                    _txtFile.Text = _recordPath;
                    BeginTranscribe(_recordPath, true);
                }
            }
            catch (Exception ex)
            {
                _recording = false;
                Native.mciSendString("close uvocrec", null, 0, IntPtr.Zero);
                MessageBox.Show(this, "Could not save the recording.\n" + ex.Message, "uVoice",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        void OnTranscribe(object sender, EventArgs e)
        {
            string path = (_txtFile.Text ?? "").Trim().Trim('"');
            if (path.Length == 0 || !File.Exists(path))
            {
                MessageBox.Show(this, "Choose a WAV or MP3 file first.", "uVoice",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            string ext = Path.GetExtension(path).ToLowerInvariant();
            if (ext != ".wav" && ext != ".mp3")
            {
                MessageBox.Show(this, "Only WAV and MP3 files are accepted.", "uVoice",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            BeginTranscribe(path, false);
        }

        void BeginTranscribe(string path, bool deleteAfter)
        {
            _btnTranscribe.Enabled = false;
            _btnTranscribe.Text = "Working...";
            _lblTime.Text = "";
            ThreadPool.QueueUserWorkItem(delegate { TranscribeWorker(path, deleteAfter); });
        }

        void TranscribeWorker(string path, bool deleteAfter)
        {
            string error = null;
            string text = "";
            string timing = "";
            try
            {
                if (QueryHealth() == ServiceState.Stopped)
                {
                    Ui(delegate
                    {
                        ApplyState(ServiceState.Loading);
                        _txtResult.Text = "Starting uVoice...";
                    });
                    RunBat("start-uvoice.bat");
                    bool ready = false;
                    for (int i = 0; i < 90; i++)
                    {
                        if (QueryHealth() == ServiceState.Running) { ready = true; break; }
                        Thread.Sleep(1000);
                    }
                    if (!ready)
                    {
                        error = "uVoice did not start in time.";
                        goto Done;
                    }
                    Ui(delegate { ApplyState(ServiceState.Running); });
                }
                else
                {
                    // wait out loading if needed
                    for (int i = 0; i < 60 && QueryHealth() == ServiceState.Loading; i++)
                        Thread.Sleep(1000);
                    if (QueryHealth() != ServiceState.Running)
                    {
                        error = "uVoice is not running yet.";
                        goto Done;
                    }
                }

                byte[] data = File.ReadAllBytes(path);
                if (data.Length == 0 || data.Length > 50 * 1024 * 1024)
                {
                    error = "The file is empty or larger than 50 MB.";
                    goto Done;
                }
                // magic-byte check on the client too
                if (!LooksLikeAudio(data))
                {
                    error = "That file does not look like a WAV or MP3.";
                    goto Done;
                }

                var sw = Stopwatch.StartNew();
                var req = (HttpWebRequest)WebRequest.Create("http://127.0.0.1:8765/transcribe");
                req.Method = "POST";
                req.ContentType = Path.GetExtension(path).Equals(".mp3", StringComparison.OrdinalIgnoreCase)
                    ? "audio/mpeg" : "audio/wav";
                req.ContentLength = data.Length;
                req.Timeout = 180000;
                req.ReadWriteTimeout = 180000;
                req.KeepAlive = false;
                req.Proxy = null;
                if (!string.IsNullOrEmpty(_token))
                    req.Headers["X-uVoice-Token"] = _token;
                using (var s = req.GetRequestStream())
                    s.Write(data, 0, data.Length);
                string body;
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream()))
                    body = sr.ReadToEnd();
                sw.Stop();

                text = Json.GetString(body, "text") ?? body;
                double seconds = Json.GetNumber(body, "seconds");
                double rtf = Json.GetNumber(body, "rtf");
                double wall = sw.Elapsed.TotalSeconds;
                string t = "Took " + wall.ToString("0.0") + " seconds";
                if (seconds > 0) t += "  ·  " + seconds.ToString("0.0") + "s of audio";
                if (rtf > 0) t += "  ·  RTF " + rtf.ToString("0.00");
                timing = t;
            }
            catch (WebException ex)
            {
                error = ReadWebError(ex);
            }
            catch (Exception ex)
            {
                error = ex.Message;
            }

        Done:
            if (deleteAfter)
            {
                try { if (File.Exists(path) && path.IndexOf("\\tmp\\uvoice-rec-") >= 0) File.Delete(path); }
                catch { }
            }
            string err2 = error, text2 = text, timing2 = timing;
            Ui(delegate
            {
                _btnTranscribe.Enabled = true;
                _btnTranscribe.Text = "Transcribe";
                if (err2 != null)
                {
                    _txtResult.Text = err2;
                    _lblTime.Text = "";
                }
                else
                {
                    _txtResult.Text = text2;
                    _lblTime.Text = timing2;
                }
            });
        }

        static bool LooksLikeAudio(byte[] data)
        {
            if (data == null || data.Length < 12) return false;
            if (data[0] == (byte)'R' && data[1] == (byte)'I' && data[2] == (byte)'F' && data[3] == (byte)'F'
                && data[8] == (byte)'W' && data[9] == (byte)'A' && data[10] == (byte)'V' && data[11] == (byte)'E')
                return true;
            if (data[0] == (byte)'I' && data[1] == (byte)'D' && data[2] == (byte)'3') return true;
            if (data[0] == 0xFF && (data[1] & 0xE0) == 0xE0) return true;
            return false;
        }

        static string ReadWebError(WebException ex)
        {
            try
            {
                if (ex.Response != null)
                {
                    using (var sr = new StreamReader(ex.Response.GetResponseStream()))
                    {
                        string body = sr.ReadToEnd();
                        string err = Json.GetString(body, "error");
                        if (!string.IsNullOrEmpty(err)) return err;
                        return body;
                    }
                }
            }
            catch { }
            return ex.Message;
        }

        void OnCopy(object sender, EventArgs e)
        {
            string t = _txtResult.Text ?? "";
            if (t.Length == 0) return;
            try { Clipboard.SetText(t); }
            catch { }
        }

        void OnClosing(object sender, FormClosingEventArgs e)
        {
            if (_allowClose) return;
            if (e.CloseReason == CloseReason.WindowsShutDown || e.CloseReason == CloseReason.TaskManagerClosing)
            {
                if (_recording) { try { Native.mciSendString("close uvocrec", null, 0, IntPtr.Zero); } catch { } }
                return;
            }
            if (_recording)
            {
                e.Cancel = true;
                MessageBox.Show(this, "Stop the recording first.", "uVoice",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            if (_state == ServiceState.Stopped)
            {
                if (_tray != null) _tray.Visible = false;
                return;
            }
            e.Cancel = true;
            using (var dlg = new CloseDialog())
            {
                dlg.ShowDialog(this);
                if (dlg.Choice == CloseChoice.StopAndQuit)
                {
                    StopService();
                    _allowClose = true;
                    if (_tray != null) _tray.Visible = false;
                    Close();
                }
                else if (dlg.Choice == CloseChoice.LeaveRunning)
                {
                    _allowClose = true;
                    if (_tray != null) _tray.Visible = false;
                    Close();
                }
                else if (dlg.Choice == CloseChoice.HideToTray)
                {
                    Hide();
                    _tray.Visible = true;
                    _tray.ShowBalloonTip(2500, "uVoice", "Still running in the tray.", ToolTipIcon.Info);
                }
            }
        }

        void Ui(Action a)
        {
            if (IsDisposed) return;
            try { BeginInvoke(a); }
            catch (ObjectDisposedException) { }
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                if (_poll != null) { _poll.Stop(); _poll.Dispose(); }
                if (_tray != null) { _tray.Visible = false; _tray.Dispose(); }
                if (_recording) { try { Native.mciSendString("close uvocrec", null, 0, IntPtr.Zero); } catch { } }
            }
            base.Dispose(disposing);
        }
    }

    sealed class CloseDialog : Form
    {
        public CloseChoice Choice = CloseChoice.Cancel;

        public CloseDialog()
        {
            Text = "uVoice";
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ShowInTaskbar = false;
            BackColor = Palette.Paper;
            Font = new Font("Segoe UI", 9.5f);
            ClientSize = new Size(360, 210);
            AutoScaleMode = AutoScaleMode.Dpi;

            var msg = new Label();
            msg.Text = "uVoice is still running. What would you like to do?";
            msg.ForeColor = Palette.Navy;
            msg.Location = new Point(20, 18);
            msg.Size = new Size(320, 40);
            Controls.Add(msg);

            var stop = Make("Stop the service and quit", CloseChoice.StopAndQuit, Palette.Navy, 70);
            var leave = Make("Leave it running and close", CloseChoice.LeaveRunning, Palette.Teal, 108);
            var tray = Make("Hide to the tray", CloseChoice.HideToTray, Palette.Navy, 146);
            Controls.Add(stop);
            Controls.Add(leave);
            Controls.Add(tray);

            CancelButton = new Button(); // Esc cancels
            var cancel = new Button();
            cancel.Text = "Cancel";
            cancel.DialogResult = DialogResult.Cancel;
            cancel.Location = new Point(240, 0);
            cancel.Size = new Size(0, 0);
            cancel.Click += delegate { Choice = CloseChoice.Cancel; Close(); };
            Controls.Add(cancel);
            CancelButton = cancel;
        }

        Button Make(string text, CloseChoice choice, Color back, int y)
        {
            var b = new Button();
            b.Text = text;
            b.Name = choice.ToString();
            b.AccessibleName = choice.ToString();
            b.FlatStyle = FlatStyle.Flat;
            b.FlatAppearance.BorderSize = 0;
            b.BackColor = back;
            b.ForeColor = Palette.White;
            b.Size = new Size(320, 30);
            b.Location = new Point(20, y);
            b.Cursor = Cursors.Hand;
            CloseChoice c = choice;
            b.Click += delegate { Choice = c; DialogResult = DialogResult.OK; Close(); };
            return b;
        }
    }

    static class Json
    {
        public static string GetString(string json, string key)
        {
            if (string.IsNullOrEmpty(json) || string.IsNullOrEmpty(key)) return null;
            string pat = "\"" + key + "\"";
            int p = json.IndexOf(pat, StringComparison.Ordinal);
            if (p < 0) return null;
            p = json.IndexOf(':', p + pat.Length);
            if (p < 0) return null;
            p++;
            while (p < json.Length && char.IsWhiteSpace(json[p])) p++;
            if (p >= json.Length) return null;
            if (json[p] != '"') return null;
            p++;
            var sb = new StringBuilder();
            while (p < json.Length)
            {
                char c = json[p++];
                if (c == '"') break;
                if (c == '\\' && p < json.Length)
                {
                    char n = json[p++];
                    if (n == 'n') sb.Append('\n');
                    else if (n == 'r') sb.Append('\r');
                    else if (n == 't') sb.Append('\t');
                    else sb.Append(n);
                }
                else sb.Append(c);
            }
            return sb.ToString();
        }

        public static double GetNumber(string json, string key)
        {
            if (string.IsNullOrEmpty(json) || string.IsNullOrEmpty(key)) return 0;
            string pat = "\"" + key + "\"";
            int p = json.IndexOf(pat, StringComparison.Ordinal);
            if (p < 0) return 0;
            p = json.IndexOf(':', p + pat.Length);
            if (p < 0) return 0;
            p++;
            while (p < json.Length && char.IsWhiteSpace(json[p])) p++;
            int e = p;
            while (e < json.Length && (char.IsDigit(json[e]) || json[e] == '.' || json[e] == '-')) e++;
            double v;
            if (double.TryParse(json.Substring(p, e - p), System.Globalization.NumberStyles.Float,
                System.Globalization.CultureInfo.InvariantCulture, out v))
                return v;
            return 0;
        }
    }
}
