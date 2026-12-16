#error "Retired installer. Use windows/package.ps1 for the WPF setup."
#ifndef AppVersion
#error AppVersion must be supplied from pubspec.yaml
#endif

[Setup]
AppId=BoynuzluKitsune.Lirvelo
AppName=Lirvelo
AppVersion={#AppVersion}
AppVerName=Lirvelo {#AppVersion}
AppPublisher=BoynuzluKitsune
AppPublisherURL=https://github.com/BoynuzluKitsune/Lirvelo
AppSupportURL=https://github.com/BoynuzluKitsune/Lirvelo/issues
AppUpdatesURL=https://github.com/BoynuzluKitsune/Lirvelo/releases
VersionInfoVersion={#AppVersion}.0
VersionInfoCompany=BoynuzluKitsune
VersionInfoProductName=Lirvelo
VersionInfoDescription=Lirvelo Desktop Music Player
DefaultDirName={localappdata}\Programs\Lirvelo
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir=..\build\installer
OutputBaseFilename=Lirvelo-v{#AppVersion}-Windows-x64-Setup
UninstallDisplayIcon={app}\lirvelo.exe
SetupIconFile=runner\resources\app_icon.ico
Compression=lzma2
SolidCompression=yes
WizardStyle=modern dark slate includetitlebar hidebevels
WizardBackColor=#0B1116
WizardImageBackColor=#0B1116
DisableWelcomePage=no
WizardImageFile=runner\resources\cover.bmp
WizardSmallImageFile=runner\resources\header.bmp
WizardImageStretch=yes
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "turkish"; MessagesFile: "compiler:Languages\Turkish.isl"

[CustomMessages]
english.CreateDesktopIcon=Create a &desktop shortcut
turkish.CreateDesktopIcon=&Masaüstü kısayolu oluştur
english.AdditionalIcons=Additional shortcuts:
turkish.AdditionalIcons=Ek kısayollar:
english.LaunchLirvelo=Launch Lirvelo
turkish.LaunchLirvelo=Lirvelo'yu başlat

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion
Source: "..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\THIRD_PARTY_LICENSES.md"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\Lirvelo"; Filename: "{app}\lirvelo.exe"; IconFilename: "{app}\lirvelo.exe"; IconIndex: 0
Name: "{userdesktop}\Lirvelo"; Filename: "{app}\lirvelo.exe"; IconFilename: "{app}\lirvelo.exe"; IconIndex: 0; Tasks: desktopicon

[Run]
Filename: "{app}\lirvelo.exe"; Description: "{cm:LaunchLirvelo}"; Flags: nowait postinstall skipifsilent

[Code]
var
  InstallModePage: TInputOptionWizardPage;
  PrefsPage: TWizardPage;
  ThemeCombo: TNewComboBox;
  OnlineCheck: TNewCheckBox;
  TrayCheck: TNewCheckBox;
  HasPreviousData: Boolean;

function IsTurkishLang: Boolean;
begin
  Result := ActiveLanguage() = 'turkish';
end;

function LirveloDataDir: string;
begin
  Result := ExpandConstant('{userappdata}\BoynuzluKitsune\Lirvelo');
end;

procedure InitializeWizard;
var
  ThemeLabel: TNewStaticText;
  DescLabel: TNewStaticText;
begin
  HasPreviousData :=
    DirExists(LirveloDataDir) or
    FileExists(ExpandConstant('{app}\lirvelo.exe'));

  if IsTurkishLang then
  begin
    InstallModePage := CreateInputOptionPage(
      wpWelcome,
      'Kurulum Türü',
      'Önceki Lirvelo kurulumu veya verileri bulundu.',
      'Mevcut kütüphane veritabanını ve ayarları koruyabilir veya tamamen temiz bir kurulum yapabilirsiniz.',
      True,
      False
    );
    InstallModePage.Add('Mevcut verileri koru ve güncelle (Önerilen)');
    InstallModePage.Add('Temiz kurulum (Eski veritabanını, listeleri ve önbelleği sil)');
  end
  else
  begin
    InstallModePage := CreateInputOptionPage(
      wpWelcome,
      'Installation Mode',
      'Previous Lirvelo installation or data detected.',
      'Choose whether to keep your existing library database and settings or perform a clean install.',
      True,
      False
    );
    InstallModePage.Add('Keep existing data and update (Recommended)');
    InstallModePage.Add('Clean install (Delete old database, playlists, cache, and settings)');
  end;
  InstallModePage.SelectedValueIndex := 0;

  if IsTurkishLang then
    PrefsPage := CreateCustomPage(
      wpSelectTasks,
      'İlk Kurulum Tercihleri',
      'Lirvelo masaüstü deneyiminizi kurulum sırasında özelleştirin.'
    )
  else
    PrefsPage := CreateCustomPage(
      wpSelectTasks,
      'Initial Setup Preferences',
      'Customize your Lirvelo desktop experience before first launch.'
    );

  ThemeLabel := TNewStaticText.Create(PrefsPage);
  ThemeLabel.Parent := PrefsPage.Surface;
  ThemeLabel.Left := 0;
  ThemeLabel.Top := ScaleY(4);
  if IsTurkishLang then
    ThemeLabel.Caption := 'Görünüm ve tema modu:'
  else
    ThemeLabel.Caption := 'Appearance and theme mode:';

  ThemeCombo := TNewComboBox.Create(PrefsPage);
  ThemeCombo.Parent := PrefsPage.Surface;
  ThemeCombo.Left := 0;
  ThemeCombo.Top := ThemeLabel.Top + ThemeLabel.Height + ScaleY(8);
  ThemeCombo.Width := PrefsPage.SurfaceWidth;
  ThemeCombo.Style := csDropDownList;
  if IsTurkishLang then
  begin
    ThemeCombo.Items.Add('Koyu (Varsayılan)');
    ThemeCombo.Items.Add('Açık');
    ThemeCombo.Items.Add('AMOLED Saf Siyah');
    ThemeCombo.Items.Add('Sistem temasını izle');
  end
  else
  begin
    ThemeCombo.Items.Add('Dark (Default)');
    ThemeCombo.Items.Add('Light');
    ThemeCombo.Items.Add('AMOLED Pure Black');
    ThemeCombo.Items.Add('Follow system theme');
  end;
  ThemeCombo.ItemIndex := 0;

  OnlineCheck := TNewCheckBox.Create(PrefsPage);
  OnlineCheck.Parent := PrefsPage.Surface;
  OnlineCheck.Left := 0;
  OnlineCheck.Top := ThemeCombo.Top + ThemeCombo.Height + ScaleY(18);
  OnlineCheck.Width := PrefsPage.SurfaceWidth;
  OnlineCheck.Checked := False;
  if IsTurkishLang then
    OnlineCheck.Caption := 'Çevrimiçi şarkı sözü ve metadata aramayı etkinleştir (HTTPS)'
  else
    OnlineCheck.Caption := 'Enable online lyrics and metadata lookup (HTTPS)';

  TrayCheck := TNewCheckBox.Create(PrefsPage);
  TrayCheck.Parent := PrefsPage.Surface;
  TrayCheck.Left := 0;
  TrayCheck.Top := OnlineCheck.Top + OnlineCheck.Height + ScaleY(12);
  TrayCheck.Width := PrefsPage.SurfaceWidth;
  TrayCheck.Checked := False;
  if IsTurkishLang then
    TrayCheck.Caption := 'Pencere kapatıldığında (X) sistem tepsisine küçült'
  else
    TrayCheck.Caption := 'Minimize to system tray when closing window (X)';

  DescLabel := TNewStaticText.Create(PrefsPage);
  DescLabel.Parent := PrefsPage.Surface;
  DescLabel.Left := 0;
  DescLabel.Top := TrayCheck.Top + TrayCheck.Height + ScaleY(20);
  DescLabel.Width := PrefsPage.SurfaceWidth;
  DescLabel.WordWrap := True;
  if IsTurkishLang then
    DescLabel.Caption := 'Not: Kurulum tamamlandıktan sonra uygulama içinde Sanzo Wada renk paletlerini, ekolayzırı ve müzik klasörlerini de seçebilirsiniz.'
  else
    DescLabel.Caption := 'Note: You can also pick Sanzo Wada palettes, equalizer presets, and music folders inside the app after installation.';
end;

function ShouldSkipPage(PageID: Integer): Boolean;
begin
  Result := False;
  if PageID = InstallModePage.ID then
    Result := not HasPreviousData;
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  DataDir: string;
  ThemeVal: string;
  LangVal: string;
  OnlineVal: string;
  TrayVal: string;
  JsonStr: string;
begin
  if (CurStep = ssInstall) and HasPreviousData and (InstallModePage.SelectedValueIndex = 1) then
  begin
    DataDir := LirveloDataDir;
    if DirExists(DataDir) then
      DelTree(DataDir, True, True, True);
  end;

  if CurStep = ssPostInstall then
  begin
    DataDir := LirveloDataDir;
    ForceDirectories(DataDir);
    case ThemeCombo.ItemIndex of
      1: ThemeVal := 'light';
      2: ThemeVal := 'amoled';
      3: ThemeVal := 'system';
    else
      ThemeVal := 'dark';
    end;
    if IsTurkishLang then LangVal := 'tr' else LangVal := 'en';
    if OnlineCheck.Checked then OnlineVal := 'true' else OnlineVal := 'false';
    if TrayCheck.Checked then TrayVal := 'true' else TrayVal := 'false';

    JsonStr :=
      '{"language":"' + LangVal +
      '","themeMode":"' + ThemeVal +
      '","onlineConsent":' + OnlineVal +
      ',"minimizeToTray":' + TrayVal + '}';
    SaveStringToFile(DataDir + '\setup_defaults.json', JsonStr, False);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  DataDir: string;
  Prompt: string;
begin
  if (CurUninstallStep = usPostUninstall) and (not UninstallSilent) then
  begin
    DataDir := LirveloDataDir;
    if DirExists(DataDir) then
    begin
      if IsTurkishLang then
        Prompt := 'Lirvelo kütüphane veritabanını, çalma listelerini ve ayarlarını saklamak ister misiniz?' + #13#10 + #13#10 + '''Hayır'' seçerseniz tüm uygulama verileri kalıcı olarak silinir.'
      else
        Prompt := 'Do you want to keep your Lirvelo library database, playlists, and settings?' + #13#10 + #13#10 + 'Choose ''No'' to permanently delete all app data.';
      if MsgBox(Prompt, mbConfirmation, MB_YESNO) = IDNO then
        DelTree(DataDir, True, True, True);
    end;
  end;
end;
