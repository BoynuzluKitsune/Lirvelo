using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
using System.Threading;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Media.Animation;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using Microsoft.Win32;

namespace LirveloSetup
{
    public static class Program
    {
        public static readonly string AppVersion = Assembly.GetExecutingAssembly().GetName().Version.ToString(3);
        public const string AppUserModelId = "BoynuzluKitsune.Lirvelo";
        public const string UninstallRegPath = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\Lirvelo";

        [STAThread]
        public static int Main(string[] args)
        {
            string previewDir = null;
            bool isUninstall = false;
            string exeName = System.IO.Path.GetFileName(Assembly.GetExecutingAssembly().Location) ?? "";
            if (exeName.IndexOf("Uninstall", StringComparison.OrdinalIgnoreCase) >= 0)
            {
                isUninstall = true;
            }

            for (int i = 0; i < args.Length; i++)
            {
                if (string.Equals(args[i], "--uninstall", StringComparison.OrdinalIgnoreCase))
                {
                    isUninstall = true;
                }
                else if (string.Equals(args[i], "--capture-previews", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length)
                {
                    previewDir = args[++i];
                }
            }

            if (!string.IsNullOrEmpty(previewDir))
            {
                Directory.CreateDirectory(previewDir);
                var win = new SetupWindow(false, true);
                win.RenderAllPreviews(previewDir);
                return 0;
            }

            var app = new Application();
            app.ShutdownMode = ShutdownMode.OnMainWindowClose;
            var mainWin = new SetupWindow(isUninstall, false);
            app.MainWindow = mainWin;
            mainWin.Show();
            return app.Run();
        }
    }

    internal static class Theme
    {
        public static readonly Color Obsidian = Color.FromRgb(11, 12, 14);
        public static readonly Color Surface = Color.FromRgb(19, 22, 27);
        public static readonly Color Elevated = Color.FromRgb(26, 30, 38);
        public static readonly Color Border = Color.FromRgb(38, 44, 54);
        public static readonly Color Text = Color.FromRgb(235, 239, 245);
        public static readonly Color Subtext = Color.FromRgb(152, 162, 179);
        public static readonly Color Accent = Color.FromRgb(76, 166, 168);
        public static readonly Color AccentDark = Color.FromRgb(56, 132, 134);
        public static readonly Color Danger = Color.FromRgb(220, 86, 86);
        public static readonly Color Success = Color.FromRgb(78, 196, 142);

        public static SolidColorBrush Brush(Color c)
        {
            var b = new SolidColorBrush(c);
            b.Freeze();
            return b;
        }
    }

    public sealed class SetupWindow : Window
    {
        private bool _isTurkish;
        private bool _isUninstall;
        private int _lastStep = -1;
        private int _step; // 0: Welcome, 1: Prefs, 2: Installing, 3: Finished, 4: Uninstall

        private string _installDir;
        private bool _existingInstallFound;
        private bool _cleanInstall;
        private string _themeMode = "system"; // system, dark, light
        private string _themePackId = "wada_255";
        private string _cornerStyle = "soft"; // sharp, soft, rounded
        private Color _accentColor = Theme.Accent;
        private Color _accentDarkColor = Theme.AccentDark;
        private bool _minimizeToTray = false;
        private bool _onlineConsent = false;
        private bool _desktopShortcut = true;
        private bool _startMenuShortcut = true;
        private bool _launchAfter = true;
        private bool _wipeDataOnUninstall = false;
        private bool _busy = false;
        private bool _uninstallComplete = false;
        private int _progressPct = 0;
        private string _progressStatus = null;

        private Grid _rootFrame;
        private StackPanel _stepRail;
        private ContentControl _bodyHost;
        private Button _langTrBtn;
        private Button _langEnBtn;
        private TextBlock _taglineText;
        private ProgressBar _progressBar;
        private TextBlock _progressStatusText;
        private TextBlock _progressPctText;

        public SetupWindow(bool isUninstall, bool headlessPreview)
        {
            _isUninstall = isUninstall;
            _step = isUninstall ? 4 : 0;
            _isTurkish = false;

            string localApp = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            _installDir = System.IO.Path.Combine(localApp, "Lirvelo");
            string registered = RegisteredDirectory();
            if (!string.IsNullOrEmpty(registered) && Directory.Exists(registered)) _installDir = registered;
            Closing += delegate(object sender, System.ComponentModel.CancelEventArgs e) { e.Cancel = _busy; };
            _existingInstallFound = File.Exists(System.IO.Path.Combine(_installDir, "lirvelo.exe")) || Directory.Exists(GetUserDataDir());

            Title = "Lirvelo Setup";
            Width = 840;
            Height = 540;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            ResizeMode = ResizeMode.NoResize;
            WindowStyle = WindowStyle.None;
            AllowsTransparency = !headlessPreview;
            Background = headlessPreview ? Theme.Brush(Theme.Obsidian) : Brushes.Transparent;
            FontFamily = new FontFamily("Segoe UI");

            BuildShell(headlessPreview);
            RefreshAll();
        }

        private double ActiveRadius
        {
            get
            {
                if (_cornerStyle == "sharp") return 4.0;
                if (_cornerStyle == "rounded") return 16.0;
                return 10.0;
            }
        }

        private void SetPalette(string id, Color accent, Color accentDark)
        {
            _themePackId = id;
            _accentColor = accent;
            _accentDarkColor = accentDark;
            RefreshAll();
        }

        private string T(string tr, string en)
        {
            return _isTurkish ? tr : en;
        }

        private string GetUserDataDir()
        {
            string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            return System.IO.Path.Combine(appData, "BoynuzluKitsune", "Lirvelo");
        }

        private void BuildShell(bool headlessPreview)
        {
            var outer = new Border
            {
                Width = 840,
                Height = 540,
                CornerRadius = headlessPreview ? new CornerRadius(0) : new CornerRadius(14),
                Background = Theme.Brush(Theme.Obsidian),
                BorderBrush = Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1)
            };

            _rootFrame = new Grid();
            _rootFrame.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(256) });
            _rootFrame.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            // Left Hero Rail
            var leftPane = new Border
            {
                Background = Theme.Brush(Theme.Surface),
                BorderBrush = Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(0, 0, 1, 0),
                CornerRadius = headlessPreview ? new CornerRadius(0) : new CornerRadius(14, 0, 0, 14),
                Padding = new Thickness(24, 24, 20, 20)
            };

            var leftGrid = new Grid();
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var heroTop = new StackPanel();
            heroTop.Children.Add(BuildLogoEmblem());

            var titleRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 16, 0, 0) };
            titleRow.Children.Add(new TextBlock
            {
                Text = "Lirvelo",
                FontSize = 24,
                FontWeight = FontWeights.Bold,
                Foreground = Theme.Brush(Theme.Text)
            });
            var verBadge = new Border
            {
                Background = Theme.Brush(Color.FromArgb(40, 76, 166, 168)),
                BorderBrush = Theme.Brush(Color.FromArgb(95, 76, 166, 168)),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(7, 2, 7, 2),
                Margin = new Thickness(10, 4, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new TextBlock
                {
                    Text = "v" + Program.AppVersion,
                    FontSize = 11,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = Theme.Brush(Theme.Accent)
                }
            };
            titleRow.Children.Add(verBadge);
            heroTop.Children.Add(titleRow);

            _taglineText = new TextBlock
            {
                FontSize = 12.5,
                Foreground = Theme.Brush(Theme.Subtext),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 6, 0, 22),
                LineHeight = 18
            };
            heroTop.Children.Add(_taglineText);
            leftGrid.Children.Add(heroTop);

            _stepRail = new StackPanel { VerticalAlignment = VerticalAlignment.Top };
            Grid.SetRow(_stepRail, 1);
            leftGrid.Children.Add(_stepRail);

            var footerText = new TextBlock
            {
                Text = "BoynuzluKitsune · Offline-First",
                FontSize = 11,
                Foreground = Theme.Brush(Color.FromRgb(105, 114, 130))
            };
            Grid.SetRow(footerText, 2);
            leftGrid.Children.Add(footerText);

            leftPane.Child = leftGrid;
            _rootFrame.Children.Add(leftPane);

            // Right Main Pane
            var rightGrid = new Grid();
            rightGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(48) });
            rightGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            Grid.SetColumn(rightGrid, 1);

            // Custom Title Bar (Draggable)
            var titleBar = new Grid { Background = Brushes.Transparent, Margin = new Thickness(24, 10, 16, 0) };
            titleBar.MouseLeftButtonDown += delegate(object s, MouseButtonEventArgs e)
            {
                if (e.ButtonState == MouseButtonState.Pressed)
                {
                    try { DragMove(); } catch { }
                }
            };

            var titleControls = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Center
            };

            var langPill = new Border
            {
                Background = Theme.Brush(Theme.Surface),
                BorderBrush = Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(7),
                Padding = new Thickness(2),
                Margin = new Thickness(0, 0, 10, 0)
            };
            var langStack = new StackPanel { Orientation = Orientation.Horizontal };
            _langEnBtn = MakeMiniLangButton("EN", delegate { _isTurkish = false; RefreshAll(); });
            _langTrBtn = MakeMiniLangButton("TR", delegate { _isTurkish = true; RefreshAll(); });
            langStack.Children.Add(_langEnBtn);
            langStack.Children.Add(_langTrBtn);
            langPill.Child = langStack;
            titleControls.Children.Add(langPill);

            titleControls.Children.Add(MakeCaptionButton("—", delegate { WindowState = WindowState.Minimized; }, false));
            titleControls.Children.Add(MakeCaptionButton("✕", delegate { if (!_busy) Close(); }, true));
            titleBar.Children.Add(titleControls);
            rightGrid.Children.Add(titleBar);

            _bodyHost = new ContentControl { Margin = new Thickness(28, 8, 28, 24) };
            Grid.SetRow(_bodyHost, 1);
            rightGrid.Children.Add(_bodyHost);

            _rootFrame.Children.Add(rightGrid);
            outer.Child = _rootFrame;
            Content = outer;
        }

        private UIElement BuildLogoEmblem()
        {
            var container = new Border
            {
                Width = 72,
                Height = 72,
                CornerRadius = new CornerRadius(18),
                Background = Theme.Brush(Color.FromRgb(11, 17, 22)),
                BorderBrush = Theme.Brush(Color.FromArgb(90, 76, 166, 168)),
                BorderThickness = new Thickness(1),
                HorizontalAlignment = HorizontalAlignment.Left,
                Effect = new DropShadowEffect
                {
                    Color = Theme.Accent,
                    BlurRadius = 20,
                    ShadowDepth = 4,
                    Opacity = 0.16
                }
            };

            using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("Lirvelo.ico"))
            {
                var decoder = new IconBitmapDecoder(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
                BitmapFrame logo = decoder.Frames[0];
                foreach (var frame in decoder.Frames)
                    if (frame.PixelWidth > logo.PixelWidth) logo = frame;
                Icon = logo;
                var image = new Image { Source = logo, Width = 68, Height = 68 };
                image.Clip = new RectangleGeometry(new Rect(0,0,68,68),16,16);
                RenderOptions.SetBitmapScalingMode(image,BitmapScalingMode.HighQuality);
                container.Child = image;
            }
            return container;
        }

        private Button MakeMiniLangButton(string label, Action onClick)
        {
            var btn = new Button
            {
                Content = label,
                FontSize = 11,
                FontWeight = FontWeights.SemiBold,
                Padding = new Thickness(9, 3, 9, 3),
                BorderThickness = new Thickness(0),
                Cursor = Cursors.Hand
            };
            btn.Template = MakeFlatButtonTemplate(new CornerRadius(5));
            btn.Click += delegate { onClick(); };
            return btn;
        }

        private Button MakeCaptionButton(string symbol, Action onClick, bool isClose)
        {
            var btn = new Button
            {
                Content = symbol,
                Width = 30,
                Height = 26,
                FontSize = 12,
                Foreground = Theme.Brush(Theme.Subtext),
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Cursor = Cursors.Hand,
                Margin = new Thickness(2, 0, 0, 0)
            };
            btn.Template = MakeFlatButtonTemplate(new CornerRadius(6), isClose ? Theme.Danger : Theme.Elevated);
            btn.Click += delegate { onClick(); };
            return btn;
        }

        private static ControlTemplate MakeFlatButtonTemplate(CornerRadius radius, Color? hoverBg = null)
        {
            var tpl = new ControlTemplate(typeof(Button));
            var border = new FrameworkElementFactory(typeof(Border), "bd");
            border.SetValue(Border.CornerRadiusProperty, radius);
            border.SetValue(Border.BackgroundProperty, new TemplateBindingExtension(Control.BackgroundProperty));
            border.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Control.BorderBrushProperty));
            border.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Control.BorderThicknessProperty));
            border.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Control.PaddingProperty));

            var cp = new FrameworkElementFactory(typeof(ContentPresenter));
            cp.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            cp.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
            border.AppendChild(cp);

            tpl.VisualTree = border;
            if (hoverBg.HasValue)
            {
                var trig = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
                trig.Setters.Add(new Setter(Control.BackgroundProperty, Theme.Brush(hoverBg.Value), "bd"));
                trig.Setters.Add(new Setter(Control.ForegroundProperty, Theme.Brush(Theme.Text)));
                tpl.Triggers.Add(trig);
            }
            return tpl;
        }

        private void RefreshAll()
        {
            _langTrBtn.Background = _isTurkish ? Theme.Brush(_accentColor) : Brushes.Transparent;
            _langTrBtn.Foreground = _isTurkish ? Theme.Brush(Theme.Obsidian) : Theme.Brush(Theme.Subtext);
            _langEnBtn.Background = !_isTurkish ? Theme.Brush(_accentColor) : Brushes.Transparent;
            _langEnBtn.Foreground = !_isTurkish ? Theme.Brush(Theme.Obsidian) : Theme.Brush(Theme.Subtext);

            _taglineText.Text = _isUninstall
                ? T("Masaüstü müzik çalar kaldırma aracı", "Desktop music player uninstaller")
                : T("İnternetsiz çalışan, hızlı masaüstü müzik çalar.", "Offline-first, fast and lossless desktop music player.");

            RebuildStepRail();
            switch (_step)
            {
                case 0:
                    _bodyHost.Content = BuildStep1();
                    break;
                case 1:
                    _bodyHost.Content = BuildStep2();
                    break;
                case 2:
                    _bodyHost.Content = BuildStep3();
                    break;
                case 3:
                    _bodyHost.Content = BuildStep4();
                    break;
                default:
                    _bodyHost.Content = BuildUninstallView();
                    break;
            }
            if (IsLoaded && _lastStep != _step && SystemParameters.ClientAreaAnimation)
            {
                var move = new TranslateTransform();
                _bodyHost.RenderTransform = move;
                var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
                move.BeginAnimation(TranslateTransform.XProperty, new DoubleAnimation(
                    _step > _lastStep ? 12 : -12, 0, TimeSpan.FromMilliseconds(200)) { EasingFunction = ease });
                _bodyHost.BeginAnimation(OpacityProperty, new DoubleAnimation(0.6,1,TimeSpan.FromMilliseconds(160)));
            }
            _lastStep = _step;
        }

        private void RebuildStepRail()
        {
            _stepRail.Children.Clear();
            if (_isUninstall)
            {
                _stepRail.Children.Add(MakeStepItem(1, T("Kaldırma Seçenekleri", "Uninstall Options"), true, _uninstallComplete));
                return;
            }

            string[] labels = new string[]
            {
                T("Kurulum Konumu", "Install Location"),
                T("İlk Kurulum Tercihleri", "Setup Preferences"),
                T("Dosyalar Kuruluyor", "Installing Files"),
                T("Kurulum Tamamlandı", "Ready to Listen")
            };
            for (int i = 0; i < labels.Length; i++)
            {
                _stepRail.Children.Add(MakeStepItem(i + 1, labels[i], i == _step, i < _step));
            }
        }

        private UIElement MakeStepItem(int num, string label, bool active, bool done)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 14) };
            var dot = new Border
            {
                Width = 24,
                Height = 24,
                CornerRadius = new CornerRadius(12),
                Background = active ? Theme.Brush(_accentColor) : done ? Theme.Brush(Color.FromArgb(40, 78, 196, 142)) : Theme.Brush(Theme.Elevated),
                BorderBrush = active ? Theme.Brush(_accentColor) : done ? Theme.Brush(Theme.Success) : Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1),
                Child = new TextBlock
                {
                    Text = done ? "✓" : num.ToString(),
                    FontSize = 11.5,
                    FontWeight = FontWeights.Bold,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    Foreground = active ? Theme.Brush(Theme.Obsidian) : done ? Theme.Brush(Theme.Success) : Theme.Brush(Theme.Subtext)
                }
            };
            row.Children.Add(dot);
            row.Children.Add(new TextBlock
            {
                Text = label,
                FontSize = 13,
                FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = active ? Theme.Brush(Theme.Text) : done ? Theme.Brush(Theme.Text) : Theme.Brush(Theme.Subtext),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(11, 0, 0, 0)
            });
            return row;
        }

        private UIElement BuildStep1()
        {
            var grid = new Grid();
            grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var stack = new StackPanel();
            stack.Children.Add(MakeHeading(T("Lirvelo’ya hoş geldiniz", "Welcome to Lirvelo Desktop")));
            stack.Children.Add(MakeSubheading(T("Lirvelo’nun kurulacağı klasörü seçin.", "Choose the install directory and how to handle any existing installation.")));

            if (_existingInstallFound)
            {
                stack.Children.Add(MakeSectionCaption(T("MEVCUT KURULUM ALGILANDI", "EXISTING INSTALLATION DETECTED")));
                stack.Children.Add(MakeOptionCard(
                    !_cleanInstall,
                    T("Verileri koruyarak güncelle (Önerilen)", "Upgrade & keep my data (Recommended)"),
                    T("Mevcut veritabanı, çalma listeleri ve ayarlar korunur.", "Keeps your existing library database, playlists, and settings."),
                    delegate { _cleanInstall = false; RefreshAll(); }
                ));
                stack.Children.Add(MakeOptionCard(
                    _cleanInstall,
                    T("Temiz kurulum yap", "Clean install"),
                    T("Verileri AppData içinde yedekler ve yeni ayarlarla başlar.", "Archives data in AppData and starts with fresh settings."),
                    delegate { _cleanInstall = true; RefreshAll(); }
                ));
            }
            else
            {
                var infoCard = MakeDarkCard(new StackPanel
                {
                    Children =
                    {
                        new TextBlock
                        {
                            Text = T("Yeni Kurulum", "Fresh Installation"),
                            FontSize = 13.5,
                            FontWeight = FontWeights.SemiBold,
                            Foreground = Theme.Brush(Theme.Text)
                        },
                        new TextBlock
                        {
                            Text = T("Yönetici izni gerektirmez. Kullanıcı profilinize temiz şekilde kurulur.", "No administrator elevation required. Installs cleanly into your user profile."),
                            FontSize = 12,
                            Foreground = Theme.Brush(Theme.Subtext),
                            TextWrapping = TextWrapping.Wrap,
                            Margin = new Thickness(0, 4, 0, 0)
                        }
                    }
                });
                infoCard.Margin = new Thickness(0, 0, 0, 14);
                stack.Children.Add(infoCard);
            }

            stack.Children.Add(MakeSectionCaption(T("HEDEF KLASÖR", "INSTALL DIRECTORY")));
            var pathRow = new Grid { Margin = new Thickness(0, 0, 0, 12) };
            pathRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            pathRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var pathBox = new TextBox
            {
                Text = _installDir,
                Height = 36,
                Padding = new Thickness(10, 8, 10, 6),
                FontSize = 12.5,
                Background = Theme.Brush(Theme.Surface),
                Foreground = Theme.Brush(Theme.Text),
                CaretBrush = Theme.Brush(Theme.Accent),
                BorderBrush = Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1),
                VerticalContentAlignment = VerticalAlignment.Center
            };
            pathBox.TextChanged += delegate { _installDir = pathBox.Text.Trim(); };
            pathRow.Children.Add(pathBox);

            var browseBtn = MakeSecondaryButton(T("Gözat...", "Browse..."), delegate
            {
                var dlg = new OpenFileDialog
                {
                    CheckFileExists = false,
                    CheckPathExists = true,
                    ValidateNames = false,
                    FileName = T("Klasör Seç", "Select Folder"),
                    InitialDirectory = Directory.Exists(_installDir) ? _installDir : Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData)
                };
                if (dlg.ShowDialog() == true)
                {
                    string chosen = System.IO.Path.GetDirectoryName(dlg.FileName);
                    if (!string.IsNullOrEmpty(chosen))
                    {
                        _installDir = chosen;
                        RefreshAll();
                    }
                }
            });
            browseBtn.Margin = new Thickness(8, 0, 0, 0);
            Grid.SetColumn(browseBtn, 1);
            pathRow.Children.Add(browseBtn);
            stack.Children.Add(pathRow);

            grid.Children.Add(stack);

            var nav = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            nav.Children.Add(MakePrimaryButton(_existingInstallFound && !_cleanInstall ? T("Güncelle", "Update") : T("Devam Et", "Continue"), delegate
            {
                try
                {
                    _installDir = InstallFiles.Root(_installDir);
                    ValidateDestination(_installDir);
                }
                catch (Exception e) { MessageBox.Show(e.Message, "Lirvelo"); return; }
                if (_existingInstallFound && !_cleanInstall) { StartInstall(); return; }
                _step = 1;
                RefreshAll();
            }));
            Grid.SetRow(nav, 1);
            grid.Children.Add(nav);
            return grid;
        }

        private UIElement BuildStep2()
        {
            var grid = new Grid();
            grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var stack = new StackPanel();
            stack.Children.Add(MakeHeading(T("Kurulum Ayarları", "Setup Preferences")));
            stack.Children.Add(MakeSubheading(T("İlk açılışta kullanılacak görünüm ve uygulama ayarlarını seçin.", "Choose appearance and defaults applied on first launch.")));

            stack.Children.Add(MakeSectionCaption(T("TEMA & RENK PALETİ", "THEME & COLOR PALETTE")));
            var modeRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 8) };
            modeRow.Children.Add(MakePillButton(T("Sistem", "System"), _themeMode == "system", delegate { _themeMode = "system"; RefreshAll(); }));
            modeRow.Children.Add(MakePillButton(T("Karanlık", "Dark"), _themeMode == "dark", delegate { _themeMode = "dark"; RefreshAll(); }));
            modeRow.Children.Add(MakePillButton(T("Aydınlık", "Light"), _themeMode == "light", delegate { _themeMode = "light"; RefreshAll(); }));
            stack.Children.Add(modeRow);

            var paletteRow = new WrapPanel { Margin = new Thickness(0, 0, 0, 10) };
            paletteRow.Children.Add(MakeSwatchPill("Kuro & Asagi", "wada_255", Color.FromRgb(76, 166, 168), Color.FromRgb(56, 132, 134)));
            paletteRow.Children.Add(MakeSwatchPill(T("Taisho", "Taisho"), "wada_340", Color.FromRgb(224, 82, 82), Color.FromRgb(182, 58, 58)));
            paletteRow.Children.Add(MakeSwatchPill(T("Showa", "Showa"), "wada_183", Color.FromRgb(217, 160, 91), Color.FromRgb(176, 124, 64)));
            paletteRow.Children.Add(MakeSwatchPill(T("Kenpou", "Kenpou"), "wada_298", Color.FromRgb(212, 168, 87), Color.FromRgb(170, 132, 62)));
            paletteRow.Children.Add(MakeSwatchPill(T("Kachi", "Kachi"), "wada_116", Color.FromRgb(110, 154, 232), Color.FromRgb(76, 118, 194)));
            stack.Children.Add(paletteRow);

            stack.Children.Add(MakeSectionCaption(T("KÖŞE STİLİ", "CORNER STYLE")));
            var cornerRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 10) };
            cornerRow.Children.Add(MakePillButton(T("Keskin", "Sharp"), _cornerStyle == "sharp", delegate { _cornerStyle = "sharp"; RefreshAll(); }));
            cornerRow.Children.Add(MakePillButton(T("Yumuşak", "Soft"), _cornerStyle == "soft", delegate { _cornerStyle = "soft"; RefreshAll(); }));
            cornerRow.Children.Add(MakePillButton(T("Yuvarlak", "Rounded"), _cornerStyle == "rounded", delegate { _cornerStyle = "rounded"; RefreshAll(); }));
            stack.Children.Add(cornerRow);

            stack.Children.Add(MakeSectionCaption(T("UYGULAMA & KISAYOLLAR", "APP & SHORTCUTS")));
            stack.Children.Add(MakeToggleCard(
                T("Kapatınca sistem tepsisine küçült", "Minimize to system tray on close"),
                T("Pencere kapatılınca çıkış yapmaz, sistem tepsisine küçülür.", "When off, clicking X exits the application directly."),
                _minimizeToTray,
                delegate(bool v) { _minimizeToTray = v; RefreshAll(); }
            ));
            stack.Children.Add(MakeToggleCard(
                T("Çevrimiçi şarkı sözü aramaya izin ver", "Allow online lyrics lookup"),
                T("İsterseniz LRCLIB üzerinden şarkı sözü arar.", "Optionally fetches synced lyrics from LRCLIB."),
                _onlineConsent,
                delegate(bool v) { _onlineConsent = v; RefreshAll(); }
            ));
            stack.Children.Add(MakeToggleCard(
                T("Masaüstü ve Başlat Menüsü kısayolları", "Desktop & Start Menu shortcuts"),
                T("Masaüstüne ve Başlat menüsüne kısayol ekler.", "Creates pinned shortcuts with native taskbar identity."),
                _desktopShortcut && _startMenuShortcut,
                delegate(bool v) { _desktopShortcut = v; _startMenuShortcut = v; RefreshAll(); }
            ));

            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Hidden,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                Content = stack
            };
            grid.Children.Add(scroll);

            var nav = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0) };
            var back = MakeSecondaryButton(T("Geri", "Back"), delegate { _step = 0; RefreshAll(); });
            back.Margin = new Thickness(0, 0, 10, 0);
            nav.Children.Add(back);
            nav.Children.Add(MakePrimaryButton(T("Şimdi Kur", "Install Now"), delegate { StartInstall(); }));
            Grid.SetRow(nav, 1);
            grid.Children.Add(nav);
            return grid;
        }

        private Button MakeSwatchPill(string label, string packId, Color accent, Color accentDark)
        {
            bool selected = _themePackId == packId;
            var content = new StackPanel { Orientation = Orientation.Horizontal };
            content.Children.Add(new Ellipse
            {
                Width = 10,
                Height = 10,
                Fill = Theme.Brush(accent),
                Margin = new Thickness(0, 0, 6, 0),
                VerticalAlignment = VerticalAlignment.Center
            });
            content.Children.Add(new TextBlock
            {
                Text = label,
                FontSize = 11.5,
                FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = selected ? Theme.Brush(Theme.Text) : Theme.Brush(Theme.Subtext),
                VerticalAlignment = VerticalAlignment.Center
            });

            var btn = new Button
            {
                Content = content,
                Background = selected ? Theme.Brush(Color.FromArgb(32, accent.R, accent.G, accent.B)) : Theme.Brush(Theme.Surface),
                BorderBrush = selected ? Theme.Brush(accent) : Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 5, 10, 5),
                Margin = new Thickness(0, 0, 6, 6),
                Cursor = Cursors.Hand
            };
            btn.Template = MakeFlatButtonTemplate(new CornerRadius(Math.Max(3, ActiveRadius - 2)), Theme.Elevated);
            btn.Click += delegate { SetPalette(packId, accent, accentDark); };
            return btn;
        }

        private UIElement BuildStep3()
        {
            var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            stack.Children.Add(MakeHeading(T("Lirvelo Kuruluyor...", "Installing Lirvelo...")));
            stack.Children.Add(MakeSubheading(T("Dosyalar çıkarılıyor ve masaüstü kısayolları hazırlanıyor.", "Extracting application files and configuring desktop integration.")));

            var cardContent = new StackPanel();
            var topRow = new Grid { Margin = new Thickness(0, 0, 0, 10) };
            _progressStatusText = new TextBlock
            {
                Text = _progressStatus ?? T("Hazırlanıyor...", "Preparing..."),
                FontSize = 12.5,
                Foreground = Theme.Brush(Theme.Text)
            };
            _progressPctText = new TextBlock
            {
                Text = _progressPct + "%",
                FontSize = 12.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = Theme.Brush(_accentColor),
                HorizontalAlignment = HorizontalAlignment.Right
            };
            topRow.Children.Add(_progressStatusText);
            topRow.Children.Add(_progressPctText);
            cardContent.Children.Add(topRow);

            _progressBar = new ProgressBar
            {
                Minimum = 0,
                Maximum = 100,
                Value = _progressPct,
                Height = 8,
                Foreground = Theme.Brush(_accentColor),
                Background = Theme.Brush(Theme.Obsidian),
                BorderThickness = new Thickness(0)
            };
            cardContent.Children.Add(_progressBar);
            stack.Children.Add(MakeDarkCard(cardContent));
            return stack;
        }

        private UIElement BuildStep4()
        {
            var grid = new Grid();
            grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            var checkBadge = new Border
            {
                Width = 48,
                Height = 48,
                CornerRadius = new CornerRadius(24),
                Background = Theme.Brush(Color.FromArgb(38, 78, 196, 142)),
                BorderBrush = Theme.Brush(Theme.Success),
                BorderThickness = new Thickness(1.5),
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(0, 0, 0, 10),
                Child = new TextBlock
                {
                    Text = "✓",
                    FontSize = 22,
                    FontWeight = FontWeights.Bold,
                    Foreground = Theme.Brush(Theme.Success),
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center
                }
            };
            stack.Children.Add(checkBadge);
            stack.Children.Add(MakeHeading(T("Lirvelo Hazır!", "Lirvelo is Ready!")));
            stack.Children.Add(MakeSubheading(T("Kurulum tamamlandı. Lirvelo'yu hemen açabilirsiniz.", "Installation completed successfully. Your music library awaits.")));

            var summary = new StackPanel();
            summary.Children.Add(new TextBlock
            {
                Text = T("Kurulum Konumu: ", "Install Path: ") + _installDir,
                FontSize = 12.5,
                Foreground = Theme.Brush(Theme.Text)
            });
            string themeLabel = _themeMode == "dark" ? T("Karanlık", "Dark")
                : _themeMode == "light" ? T("Aydınlık", "Light")
                : T("Sistem", "System");
            summary.Children.Add(new TextBlock
            {
                Text = T("Tema: ", "Theme: ") + themeLabel + " · " + T("Dil: ", "Language: ") + (_isTurkish ? "TR" : "EN"),
                FontSize = 12,
                Foreground = Theme.Brush(Theme.Subtext),
                Margin = new Thickness(0, 4, 0, 0)
            });
            var card = MakeDarkCard(summary);
            card.Margin = new Thickness(0, 0, 0, 14);
            stack.Children.Add(card);

            stack.Children.Add(MakeToggleCard(
                T("Kurulumdan sonra Lirvelo'yu başlat", "Launch Lirvelo now"),
                T("Kurulum penceresini kapatıp oynatıcıyı açar.", "Closes setup and launches the desktop player."),
                _launchAfter,
                delegate(bool v) { _launchAfter = v; RefreshAll(); }
            ));

            grid.Children.Add(stack);

            var nav = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            nav.Children.Add(MakePrimaryButton(T("Bitir", "Finish"), delegate
            {
                if (_launchAfter)
                {
                    string exe = System.IO.Path.Combine(_installDir, "lirvelo.exe");
                    if (File.Exists(exe))
                    {
                        Process.Start(new ProcessStartInfo { FileName = exe, WorkingDirectory = _installDir });
                    }
                }
                Close();
            }));
            Grid.SetRow(nav, 1);
            grid.Children.Add(nav);
            return grid;
        }

        private UIElement BuildUninstallView()
        {
            var grid = new Grid();
            grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            if (_uninstallComplete)
            {
                stack.Children.Add(MakeHeading(T("Lirvelo Kaldırıldı", "Lirvelo Uninstalled")));
                stack.Children.Add(MakeSubheading(_wipeDataOnUninstall
                    ? T("Uygulama kaldırıldı ve verilerin yedeklendi.", "Lirvelo was removed and your data was archived.")
                    : T("Uygulama kaldırıldı. Veritabanınız ve çalma listeleriniz korundu.", "Application removed. Your database and playlists were preserved.")));
                grid.Children.Add(stack);

                var doneNav = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
                doneNav.Children.Add(MakePrimaryButton(T("Kapat", "Close"), delegate { Close(); }));
                Grid.SetRow(doneNav, 1);
                grid.Children.Add(doneNav);
                return grid;
            }

            stack.Children.Add(MakeHeading(T("Lirvelo'yu Kaldır", "Uninstall Lirvelo")));
            stack.Children.Add(MakeSubheading(T("Kaldırma sırasında veritabanı ve çalma listelerinizin korunup korunmayacağını seçin.", "Choose whether to keep your database, playlists, and settings.")));

            stack.Children.Add(MakeOptionCard(
                !_wipeDataOnUninstall,
                T("Kullanıcı verilerini koru (Önerilen)", "Keep user data (Recommended)"),
                T("Müzik veritabanı, çalma listeleri ve ayarlar korunur.", "Preserves your library database, playlists, and preferences."),
                delegate { _wipeDataOnUninstall = false; RefreshAll(); }
            ));
            stack.Children.Add(MakeOptionCard(
                _wipeDataOnUninstall,
                T("Kullanıcı verilerini arşivle", "Archive user data"),
                T("Verileri AppData içinde ayrı bir yedek klasörüne taşır.", "Moves local data to a separate backup folder in AppData."),
                delegate { _wipeDataOnUninstall = true; RefreshAll(); }
            ));

            grid.Children.Add(stack);

            var nav = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
            var cancelBtn = MakeSecondaryButton(T("İptal", "Cancel"), delegate { Close(); });
            cancelBtn.Margin = new Thickness(0, 0, 10, 0);
            nav.Children.Add(cancelBtn);
            var removeBtn = MakePrimaryButton(T("Kaldır", "Uninstall"), delegate { PerformUninstall(); });
            removeBtn.Background = Theme.Brush(Theme.Danger);
            removeBtn.Foreground = Theme.Brush(Theme.Text);
            nav.Children.Add(removeBtn);
            Grid.SetRow(nav, 1);
            grid.Children.Add(nav);
            return grid;
        }

        private void StartInstall()
        {
            _busy = true;
            _progressPct = 0;
            _progressStatus = null;
            _step = 2;
            RefreshAll();

            string targetDir = _installDir;
            bool clean = _cleanInstall;
            bool configure = clean || !_existingInstallFound;
            bool appMissing = !File.Exists(System.IO.Path.Combine(targetDir, "lirvelo.exe"));
            bool desktopSc = (configure || appMissing) && _desktopShortcut;
            bool startSc = (configure || appMissing) && _startMenuShortcut;
            string themeMode = _themeMode;
            string themePackId = _themePackId;
            string cornerStyle = _cornerStyle;
            bool minTray = _minimizeToTray;
            bool consent = _onlineConsent;
            bool tr = _isTurkish;

            var thread = new Thread(delegate()
            {
                try
                {
                    EnsureClosed();
                    ValidateDestination(targetDir);
                    string stage = targetDir + ".staging-" + Guid.NewGuid().ToString("N");
                    string data = GetUserDataDir();
                    string previous = data + ".backup-" + Guid.NewGuid().ToString("N");
                    bool moved = false;
                    bool defaultsWritten = false;
                    var links = new Dictionary<string,string>();
                    try
                    {
                        Directory.CreateDirectory(stage);
                        ReportProgress(25, T("Dosyalar hazırlanıyor…", "Preparing files…"));
                        ExtractPayload(stage);
                        ReportProgress(60, T("Dosyalar doğrulanıyor…", "Verifying files…"));
                        InstallFiles.Install(targetDir, RegisteredDirectory(), stage, ManifestHash(), delegate
                        {
                            if (clean && Directory.Exists(data))
                            {
                                Directory.Move(InstallFiles.Root(data), previous);
                                moved = true;
                            }
                            if (clean || (!_existingInstallFound && !Directory.Exists(data)))
                            {
                                WriteSetupDefaults(tr ? "tr" : "en", themeMode, themePackId, cornerStyle, minTray, consent);
                                defaultsWritten = true;
                            }
                            string uninstallerPath = InstallFiles.Child(targetDir, InstallFiles.Uninstaller);
                            string exePath = System.IO.Path.Combine(targetDir, "lirvelo.exe");
                            if (desktopSc)
                            {
                                string desk = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), "Lirvelo.lnk");
                                CreateLink(links, desk, exePath, targetDir, "Lirvelo Music Player", Program.AppUserModelId);
                            }
                            if (startSc)
                            {
                                string startDir = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "Lirvelo");
                                Directory.CreateDirectory(startDir);
                                CreateLink(links, InstallFiles.Child(startDir, "Lirvelo.lnk"), exePath, targetDir, "Lirvelo Music Player", Program.AppUserModelId);
                                CreateLink(links, InstallFiles.Child(startDir, "Uninstall Lirvelo.lnk"), uninstallerPath, targetDir, "Uninstall Lirvelo", null, "--uninstall");
                            }

                            RegisterUninstallEntry(targetDir, exePath, uninstallerPath, links);
                        });
                    }
                    catch
                    {
                        foreach (var pair in links)
                            try { RemoveLink(pair.Key,pair.Value); } catch (IOException) { }
                            catch (UnauthorizedAccessException) { }
                        if (defaultsWritten && !moved) File.Delete(InstallFiles.Child(data,"setup_defaults.json"));
                        if (moved)
                        {
                            if (Directory.Exists(data)) Directory.Move(data, previous + ".partial");
                            Directory.Move(previous,data);
                        }
                        throw;
                    }
                    finally { InstallFiles.Cleanup(stage); }
                    ReportProgress(100, T("Tamamlandı!", "Done!"));
                    Thread.Sleep(220);

                    Dispatcher.Invoke(delegate
                    {
                        _busy = false;
                        _step = 3;
                        RefreshAll();
                    });
                }
                catch (Exception ex)
                {
                    Dispatcher.Invoke(delegate
                    {
                        _busy = false;
                        MessageBox.Show(ex.Message, "Lirvelo Setup", MessageBoxButton.OK, MessageBoxImage.Error);
                        _step = 0;
                        RefreshAll();
                    });
                }
            });
            thread.IsBackground = true;
            thread.Start();
        }

        private void PerformUninstall()
        {
            _busy = true;
            try
            {
                EnsureClosed();
                string self = Assembly.GetExecutingAssembly().Location;
                string exeDir = System.IO.Path.GetDirectoryName(self);
                if (!string.Equals(System.IO.Path.GetFileName(self), InstallFiles.Uninstaller, StringComparison.OrdinalIgnoreCase))
                    throw new IOException("Run LirveloUninstall.exe from the installation directory.");
                InstallFiles.Remove(exeDir, RegisteredDirectory(), ManifestHash());

                string desk = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), "Lirvelo.lnk");
                RemoveLink(desk);

                string startDir = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), "Lirvelo");
                if (Directory.Exists(startDir))
                {
                    RemoveLink(InstallFiles.Child(startDir, "Lirvelo.lnk"));
                    RemoveLink(InstallFiles.Child(startDir, "Uninstall Lirvelo.lnk"));
                    if (Directory.GetFileSystemEntries(startDir).Length == 0) Directory.Delete(startDir);
                }

                try { Registry.CurrentUser.DeleteSubKeyTree(Program.UninstallRegPath, false); } catch { }

                if (_wipeDataOnUninstall)
                {
                    string dataDir = GetUserDataDir();
                    if (Directory.Exists(dataDir)) Directory.Move(InstallFiles.Root(dataDir), dataDir + ".backup-" + Guid.NewGuid().ToString("N"));
                }

                _uninstallComplete = true;
                RefreshAll();
            }
            catch (Exception ex)
            {
                MessageBox.Show(ex.Message, "Lirvelo Uninstall", MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                _busy = false;
            }
        }

        private static string ManifestHash()
        {
            using (var key = Registry.CurrentUser.OpenSubKey(Program.UninstallRegPath))
                return key == null ? null : key.GetValue("ManifestHash") as string;
        }

        private static string RegisteredDirectory()
        {
            using (var key = Registry.CurrentUser.OpenSubKey(Program.UninstallRegPath))
                return key == null ? null : key.GetValue("InstallLocation") as string;
        }

        private void ValidateDestination(string dir)
        {
            string data = GetUserDataDir();
            if ((dir + "\\").StartsWith(data + "\\", StringComparison.OrdinalIgnoreCase) ||
                (data + "\\").StartsWith(dir + "\\", StringComparison.OrdinalIgnoreCase))
                throw new IOException("Choose a folder outside Lirvelo app data.");
            string registered = RegisteredDirectory();
            if (!String.IsNullOrEmpty(registered) && Directory.Exists(registered) &&
                !String.Equals(InstallFiles.Root(registered),dir,StringComparison.OrdinalIgnoreCase))
                throw new IOException(T("Konumu değiştirmeden önce mevcut kurulumu kaldırın.", "Uninstall the existing copy before changing its location."));
            InstallFiles.Validate(dir, registered, ManifestHash());
        }

        private void ReportProgress(int pct, string status)
        {
            Dispatcher.Invoke(delegate
            {
                _progressPct = pct;
                _progressStatus = status;
                if (_progressBar != null) _progressBar.Value = pct;
                if (_progressPctText != null) _progressPctText.Text = pct + "%";
                if (_progressStatusText != null) _progressStatusText.Text = status;
            });
        }

        private void EnsureClosed()
        {
            if (Process.GetProcessesByName("lirvelo").Length != 0)
                throw new IOException(T("Önce Lirvelo’yu sistem tepsisinden de kapatın.", "Exit Lirvelo, including the tray, before continuing."));
        }

        private static void ExtractPayload(string targetDir)
        {
            var asm = Assembly.GetExecutingAssembly();
            using (Stream stream = asm.GetManifestResourceStream("LirveloPayload.zip"))
            {
                if (stream == null) throw new InvalidOperationException("Embedded LirveloPayload.zip not found.");
                using (var archive = new ZipArchive(stream, ZipArchiveMode.Read))
                {
                    foreach (var entry in archive.Entries)
                    {
                        if (string.IsNullOrEmpty(entry.Name)) continue;
                        string dest = InstallFiles.Child(targetDir, entry.FullName);
                        string dir = System.IO.Path.GetDirectoryName(dest);
                        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
                        entry.ExtractToFile(dest, false);
                    }
                }
            }
        }

        private void WriteSetupDefaults(string language, string themeMode, string themePackId, string cornerStyle, bool minimizeToTray, bool onlineConsent)
        {
            string dataDir = GetUserDataDir();
            Directory.CreateDirectory(dataDir);
            string json = string.Format(
                "{{\n  \"language\": \"{0}\",\n  \"themeMode\": \"{1}\",\n  \"themePackId\": \"{2}\",\n  \"cornerStyle\": \"{3}\",\n  \"minimizeToTrayOnClose\": {4},\n  \"onlineConsentGranted\": {5}\n}}\n",
                language,
                themeMode,
                themePackId,
                cornerStyle,
                minimizeToTray ? "true" : "false",
                onlineConsent ? "true" : "false"
            );
            File.WriteAllText(System.IO.Path.Combine(dataDir, "setup_defaults.json"), json, Encoding.UTF8);
        }

        private static void CreateLink(Dictionary<string,string> created, string path, string exe, string dir, string description, string id, string args = "")
        {
            if (File.Exists(path)) return;
            ShortcutHelper.Create(path,exe,dir,description,id,args);
            created.Add(path,InstallFiles.Hash(path));
        }

        private static void RemoveLink(string path, string expected = null)
        {
            if (!File.Exists(path)) return;
            if (expected == null)
                using (var key = Registry.CurrentUser.OpenSubKey(Program.UninstallRegPath))
                    expected = key == null ? null : key.GetValue(path) as string;
            if (expected != null && InstallFiles.Hash(path) == expected) File.Delete(path);
        }

        private static void RegisterUninstallEntry(string installDir, string exePath, string uninstallerPath, Dictionary<string,string> links)
        {
            using (var key = Registry.CurrentUser.CreateSubKey(Program.UninstallRegPath))
            {
                if (key == null) throw new IOException("Unable to register Lirvelo.");
                var old = new Dictionary<string,object>(StringComparer.OrdinalIgnoreCase);
                foreach (string name in key.GetValueNames()) old[name] = key.GetValue(name);
                try
                {
                foreach (var pair in links) key.SetValue(pair.Key,pair.Value);
                key.SetValue("DisplayName", "Lirvelo");
                key.SetValue("DisplayVersion", Program.AppVersion);
                key.SetValue("Publisher", "BoynuzluKitsune");
                key.SetValue("InstallLocation", installDir);
                key.SetValue("ManifestHash", InstallFiles.Hash(InstallFiles.Child(installDir, InstallFiles.Manifest)));
                key.SetValue("DisplayIcon", exePath);
                key.SetValue("UninstallString", string.Format("\"{0}\" --uninstall", uninstallerPath));
                key.SetValue("NoModify", 1, RegistryValueKind.DWord);
                key.SetValue("NoRepair", 1, RegistryValueKind.DWord);
                }
                catch
                {
                    foreach (string name in key.GetValueNames())
                        if (!old.ContainsKey(name)) key.DeleteValue(name,false);
                        else if (!Object.Equals(old[name],key.GetValue(name))) key.SetValue(name,old[name]);
                    throw;
                }
            }
        }

        public void RenderAllPreviews(string outDir)
        {
            var states = new KeyValuePair<string, Action>[]
            {
                new KeyValuePair<string, Action>("step1.png", delegate { _isTurkish = false; _isUninstall = false; _existingInstallFound = true; _step = 0; }),
                new KeyValuePair<string, Action>("step2.png", delegate { _isTurkish = false; _isUninstall = false; _step = 1; }),
                new KeyValuePair<string, Action>("step3.png", delegate { _isTurkish = false; _isUninstall = false; _progressPct = 62; _progressStatus = null; _step = 2; }),
                new KeyValuePair<string, Action>("step4.png", delegate { _isTurkish = false; _isUninstall = false; _step = 3; }),
                new KeyValuePair<string, Action>("step1_tr.png", delegate { _isTurkish = true; _isUninstall = false; _existingInstallFound = true; _step = 0; }),
                new KeyValuePair<string, Action>("step2_tr.png", delegate { _isTurkish = true; _isUninstall = false; _step = 1; }),
                new KeyValuePair<string, Action>("uninstall.png", delegate { _isTurkish = false; _isUninstall = true; _uninstallComplete = false; _step = 4; })
            };

            foreach (var item in states)
            {
                item.Value();
                RefreshAll();
                var root = (FrameworkElement)Content;
                root.Measure(new Size(840, 540));
                root.Arrange(new Rect(0, 0, 840, 540));
                root.UpdateLayout();

                var rtb = new RenderTargetBitmap(840, 540, 96, 96, PixelFormats.Pbgra32);
                rtb.Render(root);
                var encoder = new PngBitmapEncoder();
                encoder.Frames.Add(BitmapFrame.Create(rtb));
                using (var fs = File.Create(System.IO.Path.Combine(outDir, item.Key)))
                {
                    encoder.Save(fs);
                }
            }
        }

        private static TextBlock MakeHeading(string text)
        {
            return new TextBlock
            {
                Text = text,
                FontSize = 21,
                FontWeight = FontWeights.Bold,
                Foreground = Theme.Brush(Theme.Text),
                Margin = new Thickness(0, 0, 0, 4)
            };
        }

        private static TextBlock MakeSubheading(string text)
        {
            return new TextBlock
            {
                Text = text,
                FontSize = 12.5,
                Foreground = Theme.Brush(Theme.Subtext),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 10)
            };
        }

        private static TextBlock MakeSectionCaption(string text)
        {
            return new TextBlock
            {
                Text = text,
                FontSize = 10.5,
                FontWeight = FontWeights.Bold,
                Foreground = Theme.Brush(Theme.Subtext),
                Margin = new Thickness(0, 2, 0, 5)
            };
        }

        private static Border MakeDarkCard(UIElement child)
        {
            return new Border
            {
                Background = Theme.Brush(Theme.Surface),
                BorderBrush = Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(10),
                Padding = new Thickness(14, 12, 14, 12),
                Child = child
            };
        }

        private UIElement MakeOptionCard(bool selected, string title, string subtitle, Action onClick)
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var radio = new Ellipse
            {
                Width = 16,
                Height = 16,
                Stroke = selected ? Theme.Brush(_accentColor) : Theme.Brush(Theme.Subtext),
                StrokeThickness = selected ? 5 : 1.5,
                Fill = Theme.Brush(Theme.Obsidian),
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(0, 0, 12, 0)
            };
            grid.Children.Add(radio);

            var textStack = new StackPanel();
            textStack.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = Theme.Brush(Theme.Text)
            });
            textStack.Children.Add(new TextBlock
            {
                Text = subtitle,
                FontSize = 11.5,
                Foreground = Theme.Brush(Theme.Subtext),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 2, 0, 0)
            });
            Grid.SetColumn(textStack, 1);
            grid.Children.Add(textStack);

            var card = new Border
            {
                Background = selected ? Theme.Brush(Color.FromArgb(28, _accentColor.R, _accentColor.G, _accentColor.B)) : Theme.Brush(Theme.Surface),
                BorderBrush = selected ? Theme.Brush(_accentColor) : Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(ActiveRadius),
                Padding = new Thickness(14, 11, 14, 11),
                Margin = new Thickness(0, 0, 0, 8),
                Cursor = Cursors.Hand,
                Child = grid
            };
            card.MouseLeftButtonUp += delegate { onClick(); };
            return card;
        }

        private UIElement MakeToggleCard(string title, string subtitle, bool value, Action<bool> onChanged)
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var textStack = new StackPanel();
            textStack.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = Theme.Brush(Theme.Text)
            });
            textStack.Children.Add(new TextBlock
            {
                Text = subtitle,
                FontSize = 11.5,
                Foreground = Theme.Brush(Theme.Subtext),
                Margin = new Thickness(0, 2, 0, 0)
            });
            grid.Children.Add(textStack);

            var track = new Border
            {
                Width = 38,
                Height = 20,
                CornerRadius = new CornerRadius(10),
                Background = value ? Theme.Brush(_accentColor) : Theme.Brush(Theme.Obsidian),
                BorderBrush = value ? Theme.Brush(_accentColor) : Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(2),
                VerticalAlignment = VerticalAlignment.Center,
                Child = new Ellipse
                {
                    Width = 14,
                    Height = 14,
                    Fill = value ? Theme.Brush(Theme.Obsidian) : Theme.Brush(Theme.Subtext),
                    HorizontalAlignment = value ? HorizontalAlignment.Right : HorizontalAlignment.Left
                }
            };
            Grid.SetColumn(track, 1);
            grid.Children.Add(track);

            var card = new Border
            {
                Background = Theme.Brush(Theme.Surface),
                BorderBrush = Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(ActiveRadius),
                Padding = new Thickness(12, 7, 12, 7),
                Margin = new Thickness(0, 0, 0, 5),
                Cursor = Cursors.Hand,
                Child = grid
            };
            card.MouseLeftButtonUp += delegate { onChanged(!value); };
            return card;
        }

        private Button MakePillButton(string label, bool selected, Action onClick)
        {
            var btn = new Button
            {
                Content = label,
                FontSize = 12.5,
                FontWeight = selected ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = selected ? Theme.Brush(Theme.Obsidian) : Theme.Brush(Theme.Text),
                Background = selected ? Theme.Brush(_accentColor) : Theme.Brush(Theme.Surface),
                BorderBrush = selected ? Theme.Brush(_accentColor) : Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1),
                Padding = new Thickness(14, 6, 14, 6),
                Margin = new Thickness(0, 0, 8, 0),
                Cursor = Cursors.Hand
            };
            btn.Template = MakeFlatButtonTemplate(new CornerRadius(Math.Max(3, ActiveRadius - 2)), selected ? _accentColor : Theme.Elevated);
            btn.Click += delegate { onClick(); };
            return btn;
        }

        private Button MakePrimaryButton(string label, Action onClick)
        {
            var btn = new Button
            {
                Content = label,
                Height = 36,
                MinWidth = 116,
                Padding = new Thickness(18, 0, 18, 0),
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = Theme.Brush(Theme.Obsidian),
                Background = Theme.Brush(_accentColor),
                BorderThickness = new Thickness(0),
                Cursor = Cursors.Hand
            };
            btn.Template = MakeFlatButtonTemplate(new CornerRadius(Math.Max(3, ActiveRadius - 2)), _accentDarkColor);
            btn.Click += delegate { onClick(); };
            return btn;
        }

        private Button MakeSecondaryButton(string label, Action onClick)
        {
            var btn = new Button
            {
                Content = label,
                Height = 36,
                MinWidth = 88,
                Padding = new Thickness(14, 0, 14, 0),
                FontSize = 12.5,
                FontWeight = FontWeights.Medium,
                Foreground = Theme.Brush(Theme.Text),
                Background = Theme.Brush(Theme.Surface),
                BorderBrush = Theme.Brush(Theme.Border),
                BorderThickness = new Thickness(1),
                Cursor = Cursors.Hand
            };
            btn.Template = MakeFlatButtonTemplate(new CornerRadius(8), Theme.Elevated);
            btn.Click += delegate { onClick(); };
            return btn;
        }
    }

    internal static class ShortcutHelper
    {
        [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
        private class ShellLink { }

        [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
        private interface IShellLinkW
        {
            void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszFile, int cchMaxPath, IntPtr pfd, int fFlags);
            void GetIDList(out IntPtr ppidl);
            void SetIDList(IntPtr pidl);
            void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszName, int cchMaxName);
            void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
            void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszDir, int cchMaxPath);
            void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
            void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszArgs, int cchMaxPath);
            void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
            void GetHotkey(out short pwHotkey);
            void SetHotkey(short wHotkey);
            void GetShowCmd(out int piShowCmd);
            void SetShowCmd(int iShowCmd);
            void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszIconPath, int cchIconPath, out int piIcon);
            void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
            void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, int dwReserved);
            void Resolve(IntPtr hwnd, int fFlags);
            void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
        }

        [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99")]
        private interface IPropertyStore
        {
            void GetCount(out uint cProps);
            void GetAt(uint iProp, out PROPERTYKEY pkey);
            void GetValue(ref PROPERTYKEY key, out PROPVARIANT pv);
            void SetValue(ref PROPERTYKEY key, ref PROPVARIANT pv);
            void Commit();
        }

        [StructLayout(LayoutKind.Sequential, Pack = 4)]
        private struct PROPERTYKEY
        {
            public Guid fmtid;
            public uint pid;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct PROPVARIANT
        {
            public ushort vt;
            public ushort r1;
            public ushort r2;
            public ushort r3;
            public IntPtr p;
            public IntPtr p2;
        }

        public static void Create(string lnkPath, string targetPath, string workDir, string description, string appUserModelId, string args = null)
        {
            var link = (IShellLinkW)new ShellLink();
            link.SetPath(targetPath);
            link.SetWorkingDirectory(workDir);
            link.SetDescription(description);
            if (!string.IsNullOrEmpty(args)) link.SetArguments(args);

            if (!string.IsNullOrEmpty(appUserModelId))
            {
                var store = (IPropertyStore)link;
                var key = new PROPERTYKEY { fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"), pid = 5 };
                var pv = new PROPVARIANT { vt = 31, p = Marshal.StringToCoTaskMemUni(appUserModelId) };
                try
                {
                    store.SetValue(ref key, ref pv);
                    store.Commit();
                }
                finally
                {
                    if (pv.p != IntPtr.Zero) Marshal.FreeCoTaskMem(pv.p);
                }
            }

            ((IPersistFile)link).Save(lnkPath, true);
        }
    }
}







