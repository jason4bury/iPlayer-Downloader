<#
.SYNOPSIS
    iPlayer Downloader - Find and download BBC iPlayer and BBC Sounds programmes with get_iplayer.

.DESCRIPTION
    PowerShell/WPF tool for finding and downloading BBC iPlayer and BBC Sounds programmes.

    A friendly window on top of get_iplayer, the free open-source BBC iPlayer and Sounds
    downloader. It lists the TV and radio programmes you can get now, with pictures, finds
    them as you type, gets every episode of a series, downloads them one after another with
    a progress bar, keeps an eye on the programmes you follow and lists everything you've
    downloaded. If get_iplayer isn't installed it offers to install it, and it says when
    there's a newer get_iplayer.

    Project layout (house style):
        <project>\Source\               the git repo (this script is in Source\src\)
        <project>\Source\assets\        icon (.ico) and logo (.png)
        <project>\Builds\               "iPlayer Downloader v<version>\" release folders, their zips and
                                        "iPlayer Downloader.lnk", made by Build.cmd (no exe)
    Settings and data: %APPDATA%\iPlayer Downloader

.NOTES
    Author:    Jason Rhodes
    Copyright: (c) 2026 Jason Rhodes - MIT licence (see LICENSE)
    Version:   see $script:AppVersion below and CHANGELOG.md
    Runs in Windows PowerShell 5.1 on an STA thread (WPF needs it).
    Not made by, or connected with, the BBC. get_iplayer is a separate program (GPL-3.0).
#>

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'

# The version lives here and in CHANGELOG.md; Build.cmd stops if they disagree.
# Two-digit minor: 1.00, 1.01 ... 1.10. The release folder is "iPlayer Downloader v<version>".
$script:AppName     = 'iPlayer Downloader'
$script:AppVersion  = '1.06'
$script:Description = 'PowerShell/WPF tool for finding and downloading BBC iPlayer and BBC Sounds programmes'
$script:Copyright   = 'Copyright (c) 2026 Jason Rhodes'
$script:RepoUrl     = 'https://github.com/jason4bury/iPlayer-Downloader'
$script:IsPrivate   = $false   # private tools keep their data in <project>\Data, inside the vault
$script:AppId       = 'jason4bury.iPlayer-Downloader'   # taskbar ID; the shortcut made by New-iPlayerDownloaderShortcut.ps1 uses the same one

# ---------------------------------------------------------------------------
#  Where is everything? No exe: this script runs from Source\src\ (while
#  developing) or from a release folder, Builds\iPlayer Downloader v<version>\ (or
#  wherever the release zip was unpacked), with assets\ beside it.
# ---------------------------------------------------------------------------
# WPF needs an STA thread. Started any other way, restart in Windows PowerShell with -STA.
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    return
}

# One taskbar button with the tool's own icon (not PowerShell's), and pinning it pins the tool.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);'
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { Write-Verbose "No taskbar ID: $($_.Exception.Message)" }

$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $script:AssetsDir) { $script:AssetsDir = Join-Path $script:ProgramDir 'assets' }

function Get-DataDir {
    <# Public tools: %APPDATA%\<App Name>. Private tools: <project>\Data, beside Source\ and
       Builds\, so nothing is written to the unencrypted drive. Never inside Source\ (keeps
       personal data out of git) or a release folder (each version has its own, so data kept
       there would be left behind by the next version). #>
    if (-not $script:IsPrivate) { return (Join-Path $env:APPDATA $script:AppName) }
    $up = Split-Path -Parent $script:ProgramDir
    # Source\src\<script> or Builds\<App> v<x.yy>\<script>: <project> is two levels up.
    if (@('Source', 'Builds') -contains (Split-Path -Leaf $up)) { return (Join-Path (Split-Path -Parent $up) 'Data') }
    return (Join-Path $script:ProgramDir 'Data')   # an unpacked release zip somewhere else
}
$script:DataDir       = Get-DataDir
$script:SettingsPath  = Join-Path $script:DataDir 'settings.json'
$script:LogPath       = Join-Path $script:DataDir "$($script:AppName).log"
$script:FollowPath    = Join-Path $script:DataDir 'following.json'   # the programmes you follow
$script:QueuePath     = Join-Path $script:DataDir 'queue.json'       # downloads still to do when the app closed
$script:ThumbDir      = Join-Path $script:DataDir 'Pictures'         # programme pictures, kept 60 days
$script:TempDir       = Join-Path $env:TEMP $script:AppName           # get_iplayer's installer while it's fetched
foreach ($d in $script:DataDir, $script:ThumbDir) { if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }

# Test hooks: a stand-in programme list (a folder holding tv.txt, radio.txt ...) and get_iplayer's
# profile folder (so tests never touch your own download history).
$script:FakeDir    = $env:IPLAYER_DOWNLOADER_FAKE
$script:ProfileDir = if ($env:IPLAYER_DOWNLOADER_PROFILE) { $env:IPLAYER_DOWNLOADER_PROFILE } else { Join-Path $env:USERPROFILE '.get_iplayer' }
$script:ReleaseApi = if ($env:IPLAYER_DOWNLOADER_RELEASES) { $env:IPLAYER_DOWNLOADER_RELEASES } else { 'https://api.github.com/repos/get-iplayer/get_iplayer_win32/releases/latest' }
$script:GipWebsite = 'https://github.com/get-iplayer/get_iplayer/wiki'

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}

try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { Write-Verbose 'TLS 1.2 already on' }

# ---------------------------------------------------------------------------
#  Small helpers
# ---------------------------------------------------------------------------
function Write-AppLog {
    param([string]$Message)
    try { Add-Content -LiteralPath $script:LogPath -Value ('{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8 }
    catch { Write-Verbose "Couldn't write the log: $($_.Exception.Message)" }
}

function Get-AssetImage {
    <# A frozen BitmapImage for a WPF Image or window Icon, or $null if the asset is missing. #>
    param([string]$Name)
    $path = Join-Path $script:AssetsDir $Name
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $img = New-Object Windows.Media.Imaging.BitmapImage
    $img.BeginInit()
    $img.StreamSource = New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))
    $img.CacheOption = 'OnLoad'
    $img.EndInit(); $img.Freeze()
    return $img
}

function Get-AppIcon {
    <# The window icon as a BitmapFrame of the whole .ico, so the taskbar gets its big, solid sizes. #>
    $path = Join-Path $script:AssetsDir 'iPlayer-Downloader.ico'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        $dec = New-Object Windows.Media.Imaging.IconBitmapDecoder ((New-Object IO.MemoryStream (, [IO.File]::ReadAllBytes($path))), 'None', 'OnLoad')
        return ($dec.Frames | Sort-Object { $_.PixelWidth } -Descending | Select-Object -First 1)
    } catch { return (Get-AssetImage 'iPlayer-Downloader.ico') }
}

function Get-AppSetting {
    <# Settings from settings.json in the data folder, with the defaults for anything unset. #>
    $s = [ordered]@{
        Look = 'Light'
        TvFolder = ''            # where TV programmes go (blank = Videos\iPlayer)
        RadioFolder = ''         # where radio programmes go (blank = Music\BBC Sounds)
        SubFolder = 'True'       # a folder for each programme
        TvQuality = 'fhd'        # fhd, hd, sd or web: the best it tries for
        RadioQuality = 'high'    # high, std or med
        Subtitles = 'False'      # get the subtitles too (a .srt file)
        SubsEmbed = 'False'      # and put them inside the video
        AtOnce = '1'             # downloads at the same time
        GipFolder = ''           # where get_iplayer is, when it isn't found by itself
        CheckUpdates = 'True'    # look for a newer get_iplayer once a day
        LastUpdateCheck = ''
        LatestGip = ''           # the newest get_iplayer seen at the last check
        AutoFollow = 'False'     # download new episodes of followed programmes when the app opens
        Tab = ''                 # the list showing when the app was closed
        Sort = 'Newest'
        HideGot = 'False'
        Window = ''              # where the window was last: left,top,width,height,maximised
    }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { if ($s.Contains($p.Name)) { $s[$p.Name] = [string]$p.Value } }
        } catch { Write-AppLog "settings.json couldn't be read: $($_.Exception.Message)" }
    }
    return $s
}

function Save-AppSetting {
    try { ConvertTo-Json -InputObject ([pscustomobject]$script:Settings) -Depth 3 | Set-Content -LiteralPath $script:SettingsPath -Encoding UTF8 }
    catch { Write-AppLog "settings.json couldn't be saved: $($_.Exception.Message)" }
}

function Get-Folder([string]$Kind) {
    <# Where downloads of this kind go: the setting, or Videos\iPlayer / Music\BBC Sounds. #>
    if ($Kind -eq 'radio') {
        if ($script:Settings.RadioFolder) { return $script:Settings.RadioFolder }
        return (Join-Path ([Environment]::GetFolderPath('MyMusic')) 'BBC Sounds')
    }
    if ($script:Settings.TvFolder) { return $script:Settings.TvFolder }
    return (Join-Path ([Environment]::GetFolderPath('MyVideos')) 'iPlayer')
}

# ---------------------------------------------------------------------------
#  Look: Light, Dark or System (follow Windows). Used from the next start.
#  Steel blue-grey with an amber progress bar.
# ---------------------------------------------------------------------------
$script:Settings = Get-AppSetting
function Test-DarkLook {
    switch ($script:Settings.Look) {
        'Dark' { return $true }
        'System' {
            try { return ([int](Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) }
            catch { return $false }  # no Windows look setting saved: use the light look
        }
        default { return $false }
    }
}
$script:Dark = Test-DarkLook
$script:Palette = if ($script:Dark) {
    @{ Page = '#0E1116'; Card = '#161B22'; Line = '#2A323D'; ScrollThumb = '#2A323D'; Ink = '#E9EEF3'; Soft = '#97A3B1'; Accent = '#9DB2CC'; AccentInk = '#0E1116'
       Field = '#0B0E12'; Hover = '#1E252E'; Select = '#26303B'; Good = '#4CC38A'; Warn = '#FF8F6B'; Bad = '#FF7A7A'; Band = '#222A33'
       Lime = '#FFB347'; LimeInk = '#1A1206'; Tile = '#26303B'; TileInk = '#FFB347' }
} else {
    @{ Page = '#F3F5F7'; Card = '#FFFFFF'; Line = '#D8DEE5'; ScrollThumb = '#848C97'; Ink = '#161B22'; Soft = '#525C69'; Accent = '#44546A'; AccentInk = '#FFFFFF'
       Field = '#FFFFFF'; Hover = '#EBEFF3'; Select = '#DDE4EB'; Good = '#1E8A57'; Warn = '#B4441A'; Bad = '#B3261E'; Band = '#E3E8ED'
       Lime = '#E69B00'; LimeInk = '#1A1206'; Tile = '#44546A'; TileInk = '#FFB347' }
}
$script:BrushConv = New-Object Windows.Media.BrushConverter
function Get-Brush([string]$Key) { return $script:BrushConv.ConvertFromString($script:Palette[$Key]) }

function Set-TitleBar([Windows.Window]$Window) {
    <# A dark title bar in the dark look (Windows 10 20H1 and later; older Windows ignores it). #>
    if (-not $script:Dark) { return }
    try {
        if (-not ('IpDwm' -as [type])) { Add-Type -Namespace '' -Name 'IpDwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);' }
        $h = (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle()
        $on = 1; [void][IpDwm]::DwmSetWindowAttribute($h, 20, [ref]$on, 4)
    } catch { Write-Verbose 'no dark title bar' }
}

function Expand-Xaml([string]$Xaml) {
    <# Puts the look's colours into a window's XAML ({Page}, {Ink} ...). #>
    foreach ($k in $script:Palette.Keys) { $Xaml = $Xaml.Replace("{$k}", $script:Palette[$k]) }
    return $Xaml
}

function New-XamlWindow {
    param([Parameter(Mandatory)][string]$Xaml, [Windows.Window]$Owner)
    $w = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml](Expand-Xaml $Xaml))))
    if ($Owner) { $w.Owner = $Owner; $w.Icon = $Owner.Icon }
    $w.Add_SourceInitialized({ Set-TitleBar $this })
    return $w
}

# Shared styles: rounded buttons (normal and accent), slim scroll bars, progress bars, text boxes,
# tick boxes, drop-down lists, list rows, tabs and chips.
$script:Styles = @'
    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="Padding" Value="14,6"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Background" Value="{Select}"/><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/><Setter Property="BorderBrush" Value="{Accent}"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderThickness="0" CornerRadius="6" Padding="{TemplateBinding Padding}" RenderTransformOrigin="0.5,0.5">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True">
            <Setter TargetName="B" Property="Opacity" Value="0.7"/>
            <Setter TargetName="B" Property="RenderTransform"><Setter.Value><ScaleTransform ScaleX="0.96" ScaleY="0.96"/></Setter.Value></Setter>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.45"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Small" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="SmallAccent" TargetType="Button" BasedOn="{StaticResource Accent}">
      <Setter Property="Padding" Value="9,4"/><Setter Property="Margin" Value="0,0,6,0"/><Setter Property="FontSize" Value="13"/>
    </Style>
    <Style x:Key="BuThumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Thumb">
        <Border x:Name="T" CornerRadius="4" Background="{ScrollThumb}"/>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="{Soft}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="BuPage" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Background" Value="Transparent"/>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Vertical">
          <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True" Width="6" HorizontalAlignment="Center" Margin="0,3">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageUpCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageDownCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Width" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" Height="6" VerticalAlignment="Center" Margin="3,0">
                <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                <Track.Thumb><Thumb Style="{StaticResource BuThumb}"/></Track.Thumb>
                <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BuPage}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
              </Track>
            </Grid>
            <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="PART_Track" Property="Height" Value="9"/></Trigger></ControlTemplate.Triggers>
          </ControlTemplate></Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style TargetType="ScrollViewer">
      <Style.Resources><SolidColorBrush x:Key="{x:Static SystemColors.ControlBrushKey}" Color="Transparent"/></Style.Resources>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Foreground" Value="{Lime}"/><Setter Property="Background" Value="{Band}"/><Setter Property="Height" Value="6"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ProgressBar">
        <Grid>
          <Border x:Name="PART_Track" CornerRadius="3" Background="{TemplateBinding Background}"/>
          <Border x:Name="PART_Indicator" CornerRadius="3" Background="{TemplateBinding Foreground}" HorizontalAlignment="Left"/>
          <Border x:Name="Moving" CornerRadius="3" Background="{TemplateBinding Foreground}" Width="70" HorizontalAlignment="Left" Visibility="Collapsed">
            <Border.RenderTransform><TranslateTransform x:Name="Slide" X="0"/></Border.RenderTransform>
          </Border>
        </Grid>
        <ControlTemplate.Triggers>
          <Trigger Property="IsIndeterminate" Value="True">
            <Setter TargetName="PART_Indicator" Property="Visibility" Value="Collapsed"/>
            <Setter TargetName="Moving" Property="Visibility" Value="Visible"/>
            <Trigger.EnterActions><BeginStoryboard><Storyboard RepeatBehavior="Forever">
              <DoubleAnimation Storyboard.TargetName="Slide" Storyboard.TargetProperty="X" From="-70" To="560" Duration="0:0:1.6"/>
            </Storyboard></BeginStoryboard></Trigger.EnterActions>
          </Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{Field}"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="BorderBrush" Value="{Line}"/>
      <Setter Property="CaretBrush" Value="{Ink}"/><Setter Property="Padding" Value="8,0"/><Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="TextBox">
        <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="6">
          <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
        <StackPanel Orientation="Horizontal" Background="Transparent">
          <Border x:Name="Box" Width="18" Height="18" CornerRadius="4" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" VerticalAlignment="Center">
            <TextBlock x:Name="Tick" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="{AccentInk}" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
          </Border>
          <ContentPresenter Margin="9,0,0,0" VerticalAlignment="Center"/>
        </StackPanel>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/></Trigger>
          <Trigger Property="IsChecked" Value="True">
            <Setter TargetName="Box" Property="Background" Value="{Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Accent}"/>
            <Setter TargetName="Tick" Property="Visibility" Value="Visible"/>
          </Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ComboToggle" TargetType="ToggleButton">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ToggleButton">
        <Border x:Name="B" Background="{Field}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6">
          <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{Soft}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Accent}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <ToggleButton Style="{StaticResource ComboToggle}" Focusable="False" ClickMode="Press"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}"/>
          <ContentPresenter Content="{TemplateBinding SelectionBoxItem}" ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}" ContentStringFormat="{TemplateBinding SelectionBoxItemStringFormat}" Margin="10,0,32,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
          <Popup IsOpen="{TemplateBinding IsDropDownOpen}" Placement="Bottom" AllowsTransparency="True" Focusable="False" PopupAnimation="Fade">
            <Border Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="6" Padding="4" Margin="0,4,0,0"
                    MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="380" VerticalScrollBarVisibility="Auto"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="10,7" CornerRadius="4"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Padding" Value="0"/><Setter Property="HorizontalContentAlignment" Value="Stretch"/><Setter Property="Foreground" Value="{Ink}"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="B" Background="Transparent" Padding="8,6" CornerRadius="6" Margin="0,0,0,2"><ContentPresenter/></Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="B" Property="Background" Value="{Select}"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ToolTip">
      <Setter Property="Foreground" Value="{Ink}"/><Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="MaxWidth" Value="460"/>
      <Setter Property="ContentTemplate"><Setter.Value><DataTemplate><TextBlock Text="{Binding}" TextWrapping="Wrap"/></DataTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{Card}"/><Setter Property="BorderBrush" Value="{Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
    </Style>
    <Style x:Key="Badge" TargetType="Border">
      <Setter Property="CornerRadius" Value="4"/><Setter Property="Padding" Value="6,1"/><Setter Property="Margin" Value="6,0,0,0"/><Setter Property="VerticalAlignment" Value="Center"/><Setter Property="Visibility" Value="Collapsed"/>
    </Style>
    <Style x:Key="Tabs" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="FontSize" Value="15"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="P" Background="Transparent" CornerRadius="6" Padding="10,5,10,3" Margin="0,0,6,4">
          <StackPanel><ContentPresenter Margin="0,0,0,4"/><Border x:Name="U" Height="3" CornerRadius="2" Background="Transparent"/></StackPanel>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="P" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter Property="FontWeight" Value="SemiBold"/><Setter TargetName="U" Property="Background" Value="{Lime}"/><Setter TargetName="P" Property="Background" Value="{Card}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="Chips" TargetType="ListBoxItem">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="{Ink}"/><Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ListBoxItem">
        <Border x:Name="P" Background="{Card}" BorderBrush="{Line}" BorderThickness="1" CornerRadius="13" Padding="11,3,11,4" Margin="0,0,6,6">
          <ContentPresenter/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="P" Property="Background" Value="{Hover}"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="P" Property="Background" Value="{Accent}"/><Setter TargetName="P" Property="BorderBrush" Value="{Accent}"/><Setter Property="Foreground" Value="{AccentInk}"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
'@

#region MESSAGES
# ---------------------------------------------------------------------------
#  Messages and questions in the app's own look (not Windows' grey MessageBox)
# ---------------------------------------------------------------------------
$script:MessageXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="Height" Width="520" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22,18,22,16">
    <TextBlock x:Name="MsgText" TextWrapping="Wrap" LineHeight="21"/>
    <DockPanel x:Name="MsgInputRow" Margin="0,12,0,0" Visibility="Collapsed">
      <Button x:Name="MsgClear" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" ToolTip="Empty the box"/>
      <TextBox x:Name="MsgInput" Height="34"/>
    </DockPanel>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="MsgYes" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="MsgNo" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Show-AppMessage {
    <# A message, or a question (with -NoText: $true for the first button). #>
    param([Parameter(Mandatory)][string]$Text, [string]$Title = $script:AppName, [string]$YesText = 'OK', [string]$NoText,
          [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText
    if ($NoText) { $no.Content = $NoText } else { $no.Visibility = 'Collapsed'; $yes.Margin = '0'; $yes.IsCancel = $true }
    $script:MsgAnswer = $false
    $yes.Add_Click({ $script:MsgAnswer = $true; $w.Close() })
    $no.Add_Click({ $w.Close() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}

function Read-AppText {
    <# Asks for a line of text. Returns it, or $null when cancelled. #>
    param([string]$Text, [string]$Title = $script:AppName, [string]$Value = '', [string]$YesText = 'OK', [Windows.Window]$Owner = $script:Window)
    $w = New-XamlWindow $script:MessageXaml $Owner
    $w.Title = $Title
    $w.FindName('MsgText').Text = $Text
    $w.FindName('MsgInputRow').Visibility = 'Visible'
    $box = $w.FindName('MsgInput'); $box.Text = $Value
    $clear = $w.FindName('MsgClear')
    $clear.IsEnabled = [bool]$Value
    $box.Add_TextChanged({ $clear.IsEnabled = [bool]$box.Text })
    $clear.Add_Click({ $box.Text = ''; [void]$box.Focus() })
    $yes = $w.FindName('MsgYes'); $no = $w.FindName('MsgNo')
    $yes.Content = $YesText; $no.Content = 'Cancel'
    $script:MsgAnswer = $null
    $yes.Add_Click({ $script:MsgAnswer = $box.Text; $w.Close() })
    $no.Add_Click({ $w.Close() })
    $w.Add_ContentRendered({ [void]$box.Focus(); $box.SelectAll() })
    [void]$w.ShowDialog()
    return $script:MsgAnswer
}

function Show-LongText {
    <# A scrolling, read-only page of text (what get_iplayer said), with Copy. #>
    param([string]$Title, [string]$Text)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="760" Height="520" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="18,16,18,14">
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
      <Button x:Name="LtCopy" Content="Copy"/>
      <Button x:Name="LtClose" Content="Close" MinWidth="80" Margin="0" IsCancel="True" IsDefault="True"/>
    </StackPanel>
    <TextBox x:Name="LtText" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" VerticalContentAlignment="Top" Padding="8,6"
             FontFamily="Consolas" FontSize="12.5" AcceptsReturn="True"/>
  </DockPanel>
</Window>
'@.Replace('STYLES', $script:Styles)
    $w = New-XamlWindow $x $script:Window
    $w.Title = $Title
    $w.FindName('LtText').Text = $Text
    $w.FindName('LtCopy').Add_Click({ [Windows.Clipboard]::SetText($Text) })
    $w.FindName('LtClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion MESSAGES

#region ABOUT-BOX
# ---------------------------------------------------------------------------
#  About box (house style): logo, name, version, the one-line description,
#  the copyright and MIT licence, the repo link and where settings live.
# ---------------------------------------------------------------------------
$script:AboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        SizeToContent="WidthAndHeight" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="22" MaxWidth="440">
    <StackPanel Orientation="Horizontal">
      <Image x:Name="AboutLogo" Width="64" Height="64" Margin="0,0,16,0" RenderOptions.BitmapScalingMode="HighQuality"/>
      <StackPanel VerticalAlignment="Center">
        <TextBlock x:Name="AboutName" FontSize="20" FontWeight="SemiBold"/>
        <TextBlock x:Name="AboutVersion" Foreground="{Soft}"/>
      </StackPanel>
    </StackPanel>
    <TextBlock x:Name="AboutDescription" TextWrapping="Wrap" Margin="0,14,0,0"/>
    <TextBlock x:Name="AboutGip" TextWrapping="Wrap" Margin="0,10,0,0" Foreground="{Soft}"/>
    <TextBlock x:Name="AboutData" TextWrapping="Wrap" Margin="0,6,0,0" Foreground="{Soft}"/>
    <TextBlock Margin="0,10,0,0"><Hyperlink x:Name="AboutRepo" Foreground="{Ink}"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
    <TextBlock x:Name="AboutCopyright" Margin="0,4,0,0" Foreground="{Soft}"/>
    <TextBlock Text="Not made by, or connected with, the BBC." Margin="0,4,0,0" Foreground="{Soft}"/>
    <Button x:Name="AboutClose" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,16,0,0" IsDefault="True" IsCancel="True"/>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Show-About {
    param([Windows.Window]$Owner)
    $w = New-XamlWindow $script:AboutXaml $Owner
    $w.Title = "About $script:AppName"
    $w.FindName('AboutLogo').Source       = Get-AssetImage 'iPlayer-Downloader.png'
    $w.FindName('AboutName').Text         = $script:AppName
    $w.FindName('AboutVersion').Text      = "Version $script:AppVersion"
    $w.FindName('AboutDescription').Text  = $script:Description
    $w.FindName('AboutGip').Text          = if ($script:Gip) { "Uses get_iplayer $($script:Gip.Version) in $($script:Gip.Folder) (free, open-source, GPL-3.0)." } else { 'Uses get_iplayer (free, open-source, GPL-3.0), which isn''t installed yet.' }
    $w.FindName('AboutData').Text         = "Settings and data: $script:DataDir"
    $w.FindName('AboutRepoText').Text     = $script:RepoUrl
    $w.FindName('AboutRepo').NavigateUri  = [Uri]$script:RepoUrl
    $w.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Start-Process $e.Uri.AbsoluteUri; $e.Handled = $true })
    $w.FindName('AboutCopyright').Text    = "$script:Copyright  ·  MIT licence"
    $w.FindName('AboutClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}
#endregion ABOUT-BOX

# ---------------------------------------------------------------------------
#  Help
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Getting started
## What it does
iPlayer Downloader finds and downloads BBC TV programmes (from BBC iPlayer) and radio programmes (from BBC Sounds), so you can watch or listen later without the internet, on any player or TV. It's a friendly window on get_iplayer, the free downloader that does the actual work.
You need to be in the UK. You need a TV Licence to download BBC TV programmes, just as you do to watch them on iPlayer; radio programmes don't need one.
## get_iplayer
- If get_iplayer isn't on this PC, the app says so at the top: Install get_iplayer fetches the newest installer from get_iplayer's own page on GitHub, checks it, and starts it (Windows asks if it can make changes).
- If it's installed somewhere unusual, I have it somewhere else... lets you show the app the folder.
- What's get_iplayer? opens get_iplayer's own help pages on the web.
- Once a day the app checks whether there's a newer get_iplayer, and offers to update it. Not now hides that offer until the next time the app opens. You can turn the check off in Settings.

=== Finding
## The lists
TV and Radio list the programmes you can download now, newest first, from the BBC's own programme lists (they cover roughly the last month). Getting them the first time each day takes about half a minute; after that they open at once. Refresh gets them again.
## Narrowing them down
- Type in the Find box to show only the programmes with all the words you type (in the name, episode, channel or description); Clear empties it.
- The channel list shows one channel, and the order list sorts by newest, A to Z, or the ones leaving iPlayer soonest.
- Tick "Hide ones I've got" to leave out what you've already downloaded.
## A programme
Pick a programme to see its picture and description on the right.
- GOT IT marks programmes you've already downloaded, IN QUEUE ones waiting to download, and LEAVING SOON ones that leave iPlayer within three days.
- All episodes finds every episode of the picked programme's series that the BBC has now, including older ones not in the lists (they show in the Episodes tab, where Download all adds every one you haven't got to Downloads).
- Open on the BBC opens the programme's page on BBC iPlayer or BBC Sounds.
- Get from a link... downloads from a BBC iPlayer or BBC Sounds web address you've copied: one episode, or a whole series.

=== Downloading
## Downloads
Download (or double-click, or Enter) adds the picked programme to Downloads, on the right. Pick several with Ctrl or Shift to add them all.
- They download one after another (or more at once, in Settings), with a progress bar and the time left.
- TV programmes come down as the picture and the sound separately, then are put together into one .mp4; radio programmes are .m4a.
## The buttons
- Stop stops the picked download (the part-done file is removed). Try again starts a stopped or failed one again.
- What happened shows what get_iplayer said, which helps when a download fails.
- Play opens a finished download, Show in folder shows it in File Explorer, and Clear finished tidies the list.
If you close the app while downloads are waiting, they carry on the next time it opens (one that was half done starts again).
## Following
- Follow adds the picked programme to Following, which lists every episode of the programmes you follow.
- Get new ones downloads the episodes you haven't got yet.
- Tick "Download new episodes when the app opens" and it does that by itself each time the app opens.
- Stop following takes the picked programme off.
## Downloaded
Downloaded lists everything downloaded with get_iplayer on this PC, by this app or by typing get_iplayer commands, newest first. Play opens it, Show in folder shows where it is, and Download again gets it again (for example in better quality, or if the file was deleted).

=== More
## Settings
- Where TV and radio programmes go (Videos\iPlayer and Music\BBC Sounds to start with), and whether each programme gets its own folder.
- The quality (TV: the best there is, up to 1080p, down to small files; radio: up to 320k).
- Subtitles (a .srt file beside the video, or inside it), and how many downloads run at once.
- Where get_iplayer is (Change folder... picks it; Find it again forgets that and looks in the usual places).
- The daily get_iplayer check (Check for a newer one now checks straight away). Untick "Check for a newer get_iplayer once a day" to stop the daily check.
- get_iplayer's website opens get_iplayer's own help pages on the web.
## Keys
- Ctrl+F goes to the Find box.
- Enter downloads the picked programme.
- In Downloads, Delete stops or removes the picked download.
## Look
The Look button switches between Light, Dark and the same as Windows, from the next start.
## What's sent over the internet
get_iplayer talks to the BBC to get the programme lists and the programmes. The app fetches programme pictures and episode details from the BBC, and checks get_iplayer's page on GitHub once a day for a newer version. Nothing about you is sent anywhere. Your settings, followed programmes and the pictures it keeps stay on this PC.
This app is not made by, or connected with, the BBC.
## Opening Help
Press F1 (or the Help button) to open this Help.
'@

function Show-Help {
    <# Help, one page per topic (buttons along the top). -Topic opens a page, such as More. #>
    param([string]$Topic = 'Getting started', $Owner = $script:Window)
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1100" Height="880" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="14.5" Background="{Card}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel Margin="24,18,24,16">
    <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
    <Button x:Name="HelpClose" DockPanel.Dock="Bottom" Content="Close" HorizontalAlignment="Right" MinWidth="80" Margin="0,14,0,0" IsCancel="True" IsDefault="True"/>
    <Border BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="0,10,0,0">
      <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/></ScrollViewer>
    </Border>
  </DockPanel>
</Window>
'@.Replace('STYLES', $script:Styles)
    $w = New-XamlWindow $x $Owner
    $w.Title = "$script:AppName Help"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $w; Pages = $pages; Host = $w.FindName('HelpHost'); Scroll = $w.FindName('HelpScroll'); Tabs = $w.FindName('HelpTabs'); Buttons = @{} }
    $state.Show = {
        param($st, [string]$Page)
        $hostPanel = $st.Host
        $hostPanel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            $b = $st.Buttons[$k]
            if ($k -eq $Page) { $b.Style = $st.Window.FindResource('Accent') } else { $b.ClearValue([Windows.FrameworkElement]::StyleProperty) }
        }
        $title = New-Object Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'SemiBold'; $title.Margin = '0,0,0,4'
        [void]$hostPanel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = Get-Brush 'Accent'; $tb.Margin = '0,16,0,6'
                [void]$hostPanel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = Get-Brush 'Accent'; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$hostPanel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$hostPanel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    foreach ($p in $pages.Keys) {
        $b = New-Object Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$state.Tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $w.FindName('HelpClose').Add_Click({ [Windows.Window]::GetWindow($this).Close() })
    [void]$w.ShowDialog()
}

#region CORE
# ---------------------------------------------------------------------------
#  The parts in C#: programmes and their lists, running get_iplayer in the
#  background, reading its progress, the download history and the pictures.
# ---------------------------------------------------------------------------
if (-not ('IpCore.Prog' -as [type])) {
    Add-Type -ReferencedAssemblies System.Core -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace IpCore
{
    public abstract class Notify : INotifyPropertyChanged
    {
        public event PropertyChangedEventHandler PropertyChanged;
        protected void Changed(string name)
        {
            PropertyChangedEventHandler h = PropertyChanged;
            if (h != null) h(this, new PropertyChangedEventArgs(name));
        }
    }

    // One programme: from the TV or radio list, an episode list, or the download history.
    public class Prog : Notify
    {
        public Prog()
        {
            Pid = ""; Kind = ""; Name = ""; File = ""; Mode = "";
            Episode = "";
            Channel = "";
            Available = DateTime.MinValue;
            Expires = DateTime.MinValue;
            ThumbUrl = "";
            Desc = "";
            SeriesNum = "";
            EpisodeNum = "";
            GotAt = DateTime.MinValue;
        }
        public string Pid { get; set; }
        public string Kind { get; set; }        // tv, radio, or "" when not known
        public string Name { get; set; }        // "Gardeners' World: 2026"
        public string Episode { get; set; }
        public string Channel { get; set; }
        public DateTime Available { get; set; }
        public DateTime Expires { get; set; }
        public int Seconds { get; set; }
        public string ThumbUrl { get; set; }
        public string Desc { get; set; }
        public string SeriesNum { get; set; }
        public string EpisodeNum { get; set; }
        public string File { get; set; }        // download history: where the file went
        public DateTime GotAt { get; set; }
        public string Mode { get; set; }        // download history: quality it was got in
        internal string Hay = "";

        public string PidText { get { return Pid; } }
        public string Title { get { return Name; } }
        public string Brand
        {
            get
            {
                int i = Name.IndexOf(": ", StringComparison.Ordinal);
                return i > 0 ? Name.Substring(0, i) : Name;
            }
        }
        public string KindWord { get { return Kind == "radio" ? "Radio" : (Kind == "tv" ? "TV" : ""); } }
        public string Length { get { return Format.Length(Seconds); } }
        public string Sub
        {
            get
            {
                var parts = new List<string>();
                if (Episode != "" && Episode != Name) parts.Add(Episode);
                if (Channel != "") parts.Add(Channel);
                if (Seconds > 0) parts.Add(Format.Length(Seconds));
                return string.Join("  ·  ", parts);
            }
        }
        public string When
        {
            get
            {
                if (GotAt != DateTime.MinValue)
                {
                    string w = "Downloaded " + Format.Day(GotAt) + " " + GotAt.ToString("HH:mm");
                    if (File == "") return w;
                    return w + (FileThere ? "" : "  ·  the file isn't there any more");
                }
                var parts = new List<string>();
                if (Available != DateTime.MinValue) parts.Add("Shown " + Format.Day(Available));
                if (Expires != DateTime.MinValue)
                {
                    double days = (Expires - DateTime.Now).TotalDays;
                    if (days < 0) parts.Add("gone from iPlayer");
                    else if (days < 1) parts.Add("leaves today");
                    else if (days < 2) parts.Add("leaves tomorrow");
                    else if (days < 400) parts.Add("leaves in " + Math.Floor(days) + " days");
                }
                return string.Join("  ·  ", parts);
            }
        }
        public bool LeavingSoon { get { return Expires != DateTime.MinValue && GotAt == DateTime.MinValue && (Expires - DateTime.Now).TotalDays < 3; } }
        public bool FileThere { get { try { return File != "" && System.IO.File.Exists(File); } catch { return false; } } }
        public string Tip
        {
            get
            {
                var sb = new StringBuilder();
                sb.Append(Name);
                if (Episode != "" && Episode != Name) sb.Append("\n").Append(Episode);
                if (Desc != "") sb.Append("\n\n").Append(Desc);
                if (File != "") sb.Append("\n\n").Append(File);
                return sb.ToString();
            }
        }
        public string WebUrl
        {
            get
            {
                if (Kind == "radio") return "https://www.bbc.co.uk/sounds/play/" + Pid;
                if (Kind == "tv") return "https://www.bbc.co.uk/iplayer/episode/" + Pid;
                return "https://www.bbc.co.uk/programmes/" + Pid;
            }
        }
        public string Initials
        {
            get
            {
                string b = Brand.Trim();
                if (b == "") return "?";
                var words = b.Split(new[] { ' ', '-', '\'' }, StringSplitOptions.RemoveEmptyEntries).Where(w => char.IsLetterOrDigit(w[0])).ToArray();
                if (words.Length == 0) return b.Substring(0, 1).ToUpperInvariant();
                if (words.Length == 1) return words[0].Substring(0, Math.Min(2, words[0].Length)).ToUpperInvariant();
                return (words[0].Substring(0, 1) + words[1].Substring(0, 1)).ToUpperInvariant();
            }
        }

        bool got; public bool Got { get { return got; } set { if (got != value) { got = value; Changed("Got"); } } }
        bool following; public bool Following { get { return following; } set { if (following != value) { following = value; Changed("Following"); } } }
        bool queued; public bool Queued { get { return queued; } set { if (queued != value) { queued = value; Changed("Queued"); } } }

        // The pictures: a file path, asked for the first time WPF shows the row, then fetched in the
        // background and kept on disk. Paths (not images) so a long list doesn't hold thousands of pictures.
        string thumbPath, bigPath; int thumbAsked, bigAsked;
        public string BigUrl { get { return ThumbUrl.Contains("/192xn/") ? ThumbUrl.Replace("/192xn/", "/640xn/") : ThumbUrl; } }
        public bool HasThumb { get { return thumbPath != null; } }
        public string ThumbPath
        {
            get
            {
                if (thumbPath == null && ThumbUrl != "" && Interlocked.Exchange(ref thumbAsked, 1) == 0) Thumbs.Ask(this, false);
                return thumbPath;
            }
        }
        public string BigPath
        {
            get
            {
                if (bigPath == null && ThumbUrl != "" && Interlocked.Exchange(ref bigAsked, 1) == 0) Thumbs.Ask(this, true);
                return bigPath ?? thumbPath;
            }
        }
        internal void SetThumb(string path, bool big)
        {
            if (big) { bigPath = path; Changed("BigPath"); }
            else { thumbPath = path; Changed("ThumbPath"); Changed("HasThumb"); if (bigPath == null) Changed("BigPath"); }
        }
        public void Refresh() { Changed("When"); Changed("Got"); Changed("LeavingSoon"); }
    }

    public static class Format
    {
        public static string Length(int s)
        {
            if (s <= 0) return "";
            int m = (int)Math.Round(s / 60.0);
            if (m < 60) return m + " min";
            return (m / 60) + "h " + (m % 60).ToString("00") + "m";
        }
        public static string Day(DateTime d)
        {
            DateTime t = DateTime.Today;
            if (d.Date == t) return "today";
            if (d.Date == t.AddDays(-1)) return "yesterday";
            if (d.Date == t.AddDays(1)) return "tomorrow";
            return d.ToString(d.Year == t.Year ? "ddd d MMM" : "d MMM yyyy");
        }
        public static string Size(double mb)
        {
            if (mb >= 1000) return (mb / 1000).ToString("0.0") + " GB";
            return mb.ToString("0") + " MB";
        }
    }

    // Picture loader: a few at a time, kept on disk so they're there at once next time.
    public static class Thumbs
    {
        public static string Dir = "";
        static readonly ConcurrentQueue<KeyValuePair<Prog, bool>> todo = new ConcurrentQueue<KeyValuePair<Prog, bool>>();
        static int running;
        const int Max = 6;

        public static void Ask(Prog p, bool big) { todo.Enqueue(new KeyValuePair<Prog, bool>(p, big)); Pump(); }
        static void Pump()
        {
            while (true)
            {
                int r = running;
                if (r >= Max || todo.IsEmpty) return;
                if (Interlocked.CompareExchange(ref running, r + 1, r) != r) continue;
                ThreadPool.QueueUserWorkItem(delegate
                {
                    try
                    {
                        KeyValuePair<Prog, bool> kv;
                        while (todo.TryDequeue(out kv)) Load(kv.Key, kv.Value);
                    }
                    finally { Interlocked.Decrement(ref running); }
                    if (!todo.IsEmpty) Pump();
                });
            }
        }
        public static string FileFor(string url)
        {
            using (var sha = SHA1.Create())
            {
                byte[] h = sha.ComputeHash(Encoding.UTF8.GetBytes(url));
                return Path.Combine(Dir, BitConverter.ToString(h).Replace("-", "").Substring(0, 20).ToLowerInvariant() + ".jpg");
            }
        }
        static void Load(Prog p, bool big)
        {
            try
            {
                string url = big ? p.BigUrl : p.ThumbUrl;
                if (url.StartsWith("file:", StringComparison.OrdinalIgnoreCase))
                {
                    string local = new Uri(url).LocalPath;
                    if (System.IO.File.Exists(local)) p.SetThumb(local, big);
                    return;
                }
                if (Dir == "") return;
                string f = FileFor(url);
                if (!System.IO.File.Exists(f))
                {
                    byte[] bytes = Web.GetBytes(url, 15000);
                    if (bytes == null || bytes.Length < 100) return;
                    string tmp = f + ".part";
                    System.IO.File.WriteAllBytes(tmp, bytes);
                    if (!System.IO.File.Exists(f)) System.IO.File.Move(tmp, f); else System.IO.File.Delete(tmp);
                }
                else { try { System.IO.File.SetLastWriteTime(f, DateTime.Now); } catch { /* only keeps the cache fresh */ } }
                p.SetThumb(f, big);
            }
            catch { /* no picture: the card shows none */ }
        }
        public static void Prune(int days)
        {
            try
            {
                if (Dir == "" || !Directory.Exists(Dir)) return;
                DateTime old = DateTime.Now.AddDays(-days);
                foreach (var f in new DirectoryInfo(Dir).GetFiles()) if (f.LastWriteTime < old || f.Name.EndsWith(".part")) { try { f.Delete(); } catch { /* in use: removed next time */ } }
            }
            catch { /* best effort tidy of the picture cache */ }
        }
    }

    public static class Web
    {
        public static string UserAgent = "iPlayer-Downloader";
        static HttpWebRequest Make(string url, int timeoutMs)
        {
            var r = (HttpWebRequest)WebRequest.Create(url);
            r.UserAgent = UserAgent;
            r.Timeout = timeoutMs; r.ReadWriteTimeout = timeoutMs;
            r.AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate;
            return r;
        }
        public static byte[] GetBytes(string url, int timeoutMs)
        {
            using (var resp = Make(url, timeoutMs).GetResponse())
            using (var s = resp.GetResponseStream())
            using (var ms = new MemoryStream()) { s.CopyTo(ms); return ms.ToArray(); }
        }
        public static string GetText(string url, int timeoutMs)
        {
            return Encoding.UTF8.GetString(GetBytes(url, timeoutMs));
        }
    }

    // A web request or file download in the background, polled by the app's timer.
    public class Fetch
    {
        public volatile bool Done;
        public string Text = "";
        public string Error = "";
        public long Got;
        public long Size;
        public static Fetch Text_(string url)
        {
            var f = new Fetch();
            ThreadPool.QueueUserWorkItem(delegate
            {
                try { f.Text = Web.GetText(url, 20000); }
                catch (Exception e) { f.Error = e.Message; }
                f.Done = true;
            });
            return f;
        }
        public static Fetch File_(string url, string path)
        {
            var f = new Fetch();
            ThreadPool.QueueUserWorkItem(delegate
            {
                try
                {
                    var r = (HttpWebRequest)WebRequest.Create(url);
                    r.UserAgent = Web.UserAgent; r.Timeout = 30000; r.ReadWriteTimeout = 60000;
                    using (var resp = r.GetResponse())
                    {
                        f.Size = resp.ContentLength;
                        using (var s = resp.GetResponseStream())
                        using (var o = System.IO.File.Create(path))
                        {
                            byte[] buf = new byte[65536]; int n;
                            while ((n = s.Read(buf, 0, buf.Length)) > 0) { o.Write(buf, 0, n); f.Got += n; }
                        }
                    }
                }
                catch (Exception e) { f.Error = e.Message; }
                f.Done = true;
            });
            return f;
        }
        public static string Sha256(string path)
        {
            using (var sha = SHA256.Create())
            using (var s = System.IO.File.OpenRead(path))
                return BitConverter.ToString(sha.ComputeHash(s)).Replace("-", "").ToLowerInvariant();
        }
    }

    // get_iplayer run in the background (no window); its lines are picked up by the app's timer.
    public class Runner
    {
        public readonly ConcurrentQueue<string> Lines = new ConcurrentQueue<string>();
        public volatile bool Done;
        public int ExitCode = -1;
        public string Error = "";
        public bool KeepLines = true;
        public readonly List<string> All = new List<string>();
        Process proc;
        public int ProcessId { get { try { return proc != null ? proc.Id : 0; } catch { return 0; } } }

        public static Runner Start(string exe, string args, string pathAdd, string workDir)
        {
            var r = new Runner();
            try
            {
                var psi = new ProcessStartInfo(exe, args);
                psi.UseShellExecute = false; psi.CreateNoWindow = true;
                psi.RedirectStandardOutput = true; psi.RedirectStandardError = true;
                psi.StandardOutputEncoding = Encoding.UTF8; psi.StandardErrorEncoding = Encoding.UTF8;
                if (workDir != "" && Directory.Exists(workDir)) psi.WorkingDirectory = workDir;
                if (pathAdd != "") psi.EnvironmentVariables["PATH"] = pathAdd + ";" + Environment.GetEnvironmentVariable("PATH");
                psi.EnvironmentVariables["PERL5LIB"] = "";
                var p = new Process(); p.StartInfo = psi; p.EnableRaisingEvents = true;
                int open = 2;
                DataReceivedEventHandler take = delegate(object s, DataReceivedEventArgs e)
                {
                    if (e.Data == null) { if (Interlocked.Decrement(ref open) == 0) r.Finish(); return; }
                    r.Lines.Enqueue(e.Data);
                    if (r.KeepLines) lock (r.All) r.All.Add(e.Data);
                };
                p.OutputDataReceived += take; p.ErrorDataReceived += take;
                p.Start();
                r.proc = p;
                p.BeginOutputReadLine(); p.BeginErrorReadLine();
            }
            catch (Exception e) { r.Error = e.Message; r.Done = true; }
            return r;
        }
        void Finish()
        {
            // WaitForExit() with no time would wait for this very reader to finish: a deadlock.
            try { if (proc.WaitForExit(120000)) ExitCode = proc.ExitCode; } catch { /* already ended */ }
            Done = true;
        }
        public string[] Take()
        {
            var list = new List<string>(); string l;
            while (Lines.TryDequeue(out l)) list.Add(l);
            return list.ToArray();
        }
        public string[] Output() { lock (All) return All.ToArray(); }
        // Stops get_iplayer and what it started (ffmpeg).
        public void Kill()
        {
            int id = ProcessId;
            if (id == 0 || Done) return;
            try
            {
                var psi = new ProcessStartInfo("taskkill.exe", "/PID " + id + " /T /F");
                psi.UseShellExecute = false; psi.CreateNoWindow = true;
                using (var k = Process.Start(psi)) k.WaitForExit(10000);
            }
            catch { try { proc.Kill(); } catch { /* already ended */ } }
        }
    }

    public static class Catalogue
    {
        public const string ListFormat = "<pid>|<name>|<episode>|<channel>|<available>|<duration>|<thumbnail>|<expires>|<seriesnum>|<episodenum>|<desc>";

        static DateTime Iso(string s)
        {
            DateTime d;
            if (DateTime.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out d)) return d.ToLocalTime();
            return DateTime.MinValue;
        }
        static DateTime Unix(string s)
        {
            long n;
            if (long.TryParse(s, out n) && n > 0) return new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(n).ToLocalTime();
            return DateTime.MinValue;
        }
        static string Clean(string s)
        {
            if (s == null) return "";
            s = s.Trim();
            if (s.StartsWith("<") && s.EndsWith(">")) return "";   // a field get_iplayer didn't have
            return s;
        }
        public static bool IsPid(string s) { return Regex.IsMatch(s ?? "", "^[bmpwlnc][0-9a-z]{7,15}$"); }

        public static List<Prog> Parse(string[] lines, string kind)
        {
            var list = new List<Prog>();
            var seen = new HashSet<string>();
            foreach (string line in lines)
            {
                if (line == null || line.IndexOf('|') < 0) continue;
                string[] f = line.Split('|');
                if (f.Length < 10 || !IsPid(f[0].Trim())) continue;
                var p = new Prog();
                p.Pid = f[0].Trim(); p.Kind = kind;
                if (!seen.Add(p.Pid)) continue;
                p.Name = Clean(f[1]); p.Episode = Clean(f[2]); p.Channel = Clean(f[3]);
                p.Available = Iso(Clean(f[4]));
                int sec; if (int.TryParse(Clean(f[5]), out sec)) p.Seconds = sec;
                p.ThumbUrl = Clean(f[6]);
                p.Expires = Unix(Clean(f[7]));
                p.SeriesNum = Clean(f[8]); p.EpisodeNum = Clean(f[9]);
                p.Desc = f.Length > 10 ? Clean(string.Join("|", f, 10, f.Length - 10)) : "";
                Index(p);
                list.Add(p);
            }
            return list;
        }
        internal static void Index(Prog p)
        {
            p.Hay = (p.Name + " " + p.Episode + " " + p.Channel + " " + p.Desc + " " + p.Pid).ToLowerInvariant();
        }

        // --pid-recursive-list lines: "Name - Episode, Channel, pid"
        public static List<Prog> ParseEpisodes(string[] lines, IDictionary<string, Prog> known)
        {
            var list = new List<Prog>();
            var seen = new HashSet<string>();
            foreach (string raw in lines)
            {
                string line = (raw ?? "").Trim();
                int c2 = line.LastIndexOf(", ", StringComparison.Ordinal);
                if (c2 < 0) continue;
                string pid = line.Substring(c2 + 2).Trim();
                if (!IsPid(pid) || !seen.Add(pid)) continue;
                Prog k;
                if (known != null && known.TryGetValue(pid, out k)) { list.Add(k); continue; }
                string rest = line.Substring(0, c2);
                int c1 = rest.LastIndexOf(", ", StringComparison.Ordinal);
                string channel = c1 >= 0 ? rest.Substring(c1 + 2) : "";
                string title = c1 >= 0 ? rest.Substring(0, c1) : rest;
                var p = new Prog();
                p.Pid = pid; p.Channel = channel;
                int d = title.LastIndexOf(" - ", StringComparison.Ordinal);
                if (d > 0) { p.Name = title.Substring(0, d); p.Episode = title.Substring(d + 3); }
                else p.Name = title;
                p.Kind = GuessKind(channel);
                Index(p);
                list.Add(p);
            }
            return list;
        }
        public static string GuessKind(string channel)
        {
            string c = (channel ?? "").ToLowerInvariant();
            if (c == "") return "";
            if (c.Contains("radio") || c.Contains("sounds") || c.Contains("world service") || c.Contains("5 live") || c.Contains("6 music")
                || c.Contains("1xtra") || c.Contains("asian network") || c.Contains("bbc wm") || c.Contains("bbc essex") || c.Contains("bbc newcastle")
                || c.Contains("bbc tees") || c.Contains("three counties") || c.Contains("bbc coventry") || c.Contains("bbc surrey") || c.Contains("bbc sussex")
                || c.Contains("bbc kent") || c.Contains("bbc somerset") || c.Contains("bbc wiltshire") || c.Contains("bbc hereford")) return "radio";
            return "tv";
        }

        public static List<Prog> Filter(IEnumerable<Prog> all, string words, string channel, string sort, bool hideGot)
        {
            string[] w = (words ?? "").ToLowerInvariant().Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
            IEnumerable<Prog> q = all;
            if (!string.IsNullOrEmpty(channel)) q = q.Where(p => p.Channel == channel);
            if (hideGot) q = q.Where(p => !p.Got);
            if (w.Length > 0) q = q.Where(p => w.All(x => p.Hay.Contains(x)));
            switch (sort)
            {
                case "Name": q = q.OrderBy(p => p.Name, StringComparer.CurrentCultureIgnoreCase).ThenBy(p => p.Available); break;
                case "Leaving": q = q.Where(p => p.Expires != DateTime.MinValue).OrderBy(p => p.Expires); break;
                case "Got": q = q.OrderByDescending(p => p.GotAt); break;
                case "Keep": break;
                default: q = q.OrderByDescending(p => p.Available).ThenBy(p => p.Name); break;
            }
            return q.ToList();
        }
        public static List<string> Channels(IEnumerable<Prog> all)
        {
            return all.Where(p => p.Channel != "").GroupBy(p => p.Channel).OrderByDescending(g => g.Count()).ThenBy(g => g.Key).Select(g => g.Key).ToList();
        }
        public static Dictionary<string, Prog> ByPid(IEnumerable<Prog> all)
        {
            var d = new Dictionary<string, Prog>();
            foreach (var p in all) if (!d.ContainsKey(p.Pid)) d[p.Pid] = p;
            return d;
        }
        // Pid from a BBC web address (iPlayer, Sounds or /programmes/), or a bare pid.
        public static string PidFromLink(string text)
        {
            string t = (text ?? "").Trim();
            if (IsPid(t.ToLowerInvariant())) return t.ToLowerInvariant();
            Match m = Regex.Match(t, @"(?:iplayer/(?:episode|episodes|brand)|sounds/(?:play|series|brand)|programmes)/([bmpwlnc][0-9a-z]{7,15})(?:[/?#]|$)", RegexOptions.IgnoreCase);
            if (m.Success) return m.Groups[1].Value.ToLowerInvariant();
            return "";
        }
    }

    // get_iplayer's download_history: what's been downloaded before (by the app or by hand).
    public static class History
    {
        public static List<Prog> Read(string path)
        {
            var list = new List<Prog>();
            if (!System.IO.File.Exists(path)) return list;
            var byPid = new Dictionary<string, Prog>();
            string[] lines;
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (var sr = new StreamReader(fs, Encoding.UTF8)) lines = sr.ReadToEnd().Split('\n');
            foreach (string raw in lines)
            {
                string line = raw.TrimEnd('\r');
                string[] f = line.Split('|');
                if (f.Length < 7 || !Catalogue.IsPid(f[0])) continue;
                var p = new Prog();
                p.Pid = f[0]; p.Name = f[1]; p.Episode = f[2]; p.Kind = f[3];
                long t; if (long.TryParse(f[4], out t)) p.GotAt = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(t).ToLocalTime();
                p.Mode = f[5]; p.File = f[6];
                int sec; if (f.Length > 8 && int.TryParse(f[8], out sec)) p.Seconds = sec;
                if (f.Length > 9) p.Desc = f[9];
                if (f.Length > 10) p.Channel = f[10];
                if (f.Length > 12) p.ThumbUrl = f[12];
                if (f.Length > 16) { p.EpisodeNum = f[15]; p.SeriesNum = f[16]; }
                p.Got = true;
                Catalogue.Index(p);
                byPid[p.Pid] = p;   // a later line for the same pid wins
            }
            list.AddRange(byPid.Values.OrderByDescending(x => x.GotAt));
            return list;
        }
    }

    // One download in the queue.
    public class Job : Notify
    {
        public Prog Prog;
        public string Pid = "";
        public string Folder = "";
        public bool Again;
        public Runner Runner;
        public DateTime Started = DateTime.MinValue;
        public readonly List<string> Log = new List<string>();
        public string LastProblem = "";
        public bool Cancelled;
        public bool AlreadyGot;
        double video = -1, audio = -1, single = -1;

        public string Name { get { return Prog.Name; } }
        public string Episode { get { return Prog.Episode != Prog.Name ? Prog.Episode : ""; } }
        public Prog Item { get { return Prog; } }

        string state = "Waiting";
        // Waiting, Downloading, Finishing, Done, Failed, Stopped
        public string State { get { return state; } set { if (state != value) { state = value; Changed("State"); Changed("Active"); Changed("Finished"); Changed("IsDone"); Changed("IsBad"); } } }
        public bool Active { get { return state == "Downloading" || state == "Finishing"; } }
        public bool Finished { get { return state == "Done" || state == "Failed" || state == "Stopped"; } }
        public bool IsDone { get { return state == "Done"; } }
        public bool IsBad { get { return state == "Failed"; } }

        string detail = "Waiting"; public string Detail { get { return detail; } set { if (detail != value) { detail = value; Changed("Detail"); } } }
        double percent; public double Percent { get { return percent; } set { if (Math.Abs(percent - value) > 0.01) { percent = value; Changed("Percent"); } } }
        string file = ""; public string File { get { return file; } set { file = value; Changed("File"); } }

        static readonly Regex Prog_ = new Regex(@"^\s*([\d.]+)%\s+of\s+~?\s*([\d.]+)\s*MB\s+@\s*([\d.-]+)\s*Mb/s\s+ETA:\s*([\d:-]+).*\[([^\]]*)\]\s*$");
        static readonly Regex Downloading = new Regex(@"^INFO: Downloading (tv|radio): '(.*) \(([0-9a-z]+)\) \[(.*)\]'");

        // Reads one line of get_iplayer's output.
        public void Read(string line)
        {
            if (line == null) return;
            string l = line.TrimEnd();
            if (l.Trim() == "" || Regex.IsMatch(l, @"^\.+$")) return;
            Match m = Prog_.Match(l);
            if (m.Success)
            {
                double pc = double.Parse(m.Groups[1].Value, CultureInfo.InvariantCulture);
                double mb = double.Parse(m.Groups[2].Value, CultureInfo.InvariantCulture);
                string kind = m.Groups[5].Value.ToLowerInvariant();
                if (kind.Contains("audio") && kind.Contains("video")) single = pc;
                else if (kind.Contains("video")) video = pc;
                else if (kind.Contains("audio")) audio = pc;
                else single = pc;
                double all;
                if (single >= 0) all = single;
                else if (Prog.Kind == "radio" || (video < 0 && Prog.Kind != "tv")) all = Math.Max(0, audio);
                else all = Math.Max(0, video) * 0.88 + Math.Max(0, audio) * 0.12;
                State = "Downloading";
                Percent = Math.Min(100, all);
                string what = kind.Contains("audio") && !kind.Contains("video") && Prog.Kind == "tv" ? "the sound" : (kind.Contains("video") && !kind.Contains("audio") ? "the picture" : "");
                var parts = new List<string>();
                parts.Add(Percent.ToString("0") + "%");
                if (what != "") parts.Add("getting " + what);
                if (mb > 0) parts.Add("about " + Format.Size(mb) + (what != "" ? "" : ""));
                string rate = m.Groups[3].Value;
                if (!rate.StartsWith("-")) parts.Add(rate + " Mb/s");
                string eta = m.Groups[4].Value;
                TimeSpan ts;
                if (!eta.StartsWith("-") && TimeSpan.TryParse(eta, CultureInfo.InvariantCulture, out ts))
                {
                    if (ts.TotalSeconds < 60) parts.Add("under a minute left");
                    else parts.Add(Math.Ceiling(ts.TotalMinutes) + " min left");
                }
                Detail = string.Join("  ·  ", parts);
                return;
            }
            if (Log.Count < 2000) Log.Add(l);
            Match d = Downloading.Match(l);
            if (d.Success)
            {
                State = "Downloading";
                if (Prog.Kind == "") Prog.Kind = d.Groups[1].Value;
                Detail = "Starting...";
                if (Prog.Name == "" || Prog.Name == Prog.Pid)
                {
                    string ne = d.Groups[2].Value;
                    int i = ne.LastIndexOf(" - ", StringComparison.Ordinal);
                    if (i > 0) { Prog.Name = ne.Substring(0, i); Prog.Episode = ne.Substring(i + 3); } else Prog.Name = ne;
                    Changed("Name"); Changed("Episode");
                }
                return;
            }
            if (l.StartsWith("INFO: Converting") || l.StartsWith("INFO: Tagging") || l.StartsWith("INFO: Merging"))
            {
                State = "Finishing"; Percent = 100; Detail = "Putting the file together...";
                return;
            }
            if (l.Contains("already in history"))
            {
                AlreadyGot = true;
                return;
            }
            if (l.StartsWith("INFO: Downloading subtitles")) { Detail = "Getting the subtitles..."; return; }
            if (l.StartsWith("WARNING:") || l.StartsWith("ERROR:"))
            {
                string t = Regex.Replace(l, @"^(WARNING|ERROR):\s*", "");
                if (t.Contains("outside the UK")) LastProblem = "The BBC only lets this be downloaded in the UK.";
                else if (t.StartsWith("No media streams found") || t.StartsWith("No streams available")) LastProblem = "The BBC has no copy of this programme to download (it may have just left iPlayer, or not be ready yet).";
                else if (!t.StartsWith("Use --") && !t.Contains("retry)") && !t.StartsWith("Raw ") && !t.Contains("subtitles")) LastProblem = t;
            }
        }
    }

    public static class Version
    {
        // "3.36.0", "v3.37", "3.37.0-MSWin32-x64" -> comparable Version
        public static System.Version Parse(string s)
        {
            Match m = Regex.Match(s ?? "", @"(\d+)\.(\d+)(?:\.(\d+))?");
            if (!m.Success) return new System.Version(0, 0);
            return new System.Version(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), m.Groups[3].Success ? int.Parse(m.Groups[3].Value) : 0);
        }
        // Reads "my $version_text = "3.36.0-..."" or "my $version = 3.36;" from get_iplayer.pl.
        public static string OfScript(string path)
        {
            try
            {
                using (var sr = new StreamReader(path))
                {
                    for (int i = 0; i < 80; i++)
                    {
                        string l = sr.ReadLine(); if (l == null) break;
                        Match m = Regex.Match(l, "^my \\$version_text = \"(\\d+\\.\\d+(?:\\.\\d+)?)");
                        if (m.Success) return m.Groups[1].Value;
                        m = Regex.Match(l, "^my \\$version = (\\d+\\.\\d+);");
                        if (m.Success) return m.Groups[1].Value + ".0";
                    }
                }
            }
            catch { /* unreadable script: version unknown */ }
            return "";
        }
    }
}
'@
}
#endregion CORE

#region GET_IPLAYER
# ---------------------------------------------------------------------------
#  Finding get_iplayer and running it. get_iplayer.pl is run by the Perl that
#  comes with it (not through get_iplayer.cmd, whose cmd.exe trips over the
#  | in a list format), with its own perl\bin and utils\bin (ffmpeg) first on PATH.
# ---------------------------------------------------------------------------
function Test-GipFolder([string]$Folder) {
    if (-not $Folder -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $null }
    $script = Join-Path $Folder 'get_iplayer.pl'
    if (-not (Test-Path -LiteralPath $script)) { return $null }
    $perl = Join-Path $Folder 'perl\bin\perl.exe'
    if (-not (Test-Path -LiteralPath $perl)) {
        $cmd = Get-Command perl.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $cmd) { return $null }
        $perl = $cmd.Source
    }
    $add = @((Join-Path $Folder 'perl\bin'), (Join-Path $Folder 'utils\bin')) | Where-Object { Test-Path -LiteralPath $_ }
    return [pscustomobject]@{ Folder = $Folder; Perl = $perl; Script = $script; PathAdd = ($add -join ';'); Version = [IpCore.Version]::OfScript($script) }
}

function Find-Gip {
    <# get_iplayer's folder: the one picked in Settings, then where its installer puts it, then PATH. #>
    $places = New-Object Collections.Generic.List[string]
    if ($null -ne $env:IPLAYER_DOWNLOADER_GIP) {
        $places.Add($env:IPLAYER_DOWNLOADER_GIP)   # tests: only here (blank = "not installed")
    } else {
        if ($script:Settings.GipFolder) { $places.Add($script:Settings.GipFolder) }
        $places.Add((Join-Path $env:ProgramFiles 'get_iplayer'))
        if (${env:ProgramFiles(x86)}) { $places.Add((Join-Path ${env:ProgramFiles(x86)} 'get_iplayer')) }
        $places.Add((Join-Path $env:LOCALAPPDATA 'Programs\get_iplayer'))
        foreach ($root in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall') {
            try {
                Get-ChildItem -LiteralPath $root -ErrorAction Stop | Where-Object { $_.PSChildName -like 'get_iplayer*' } | ForEach-Object {
                    $loc = (Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue).InstallLocation
                    if ($loc) { $places.Add($loc.TrimEnd('\')) }
                }
            } catch { Write-Verbose "no $root" }
        }
        foreach ($n in 'get_iplayer.cmd', 'get_iplayer.pl') {
            $c = Get-Command $n -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($c -and $c.Source) { $places.Add((Split-Path -Parent $c.Source)) }
        }
    }
    foreach ($p in $places) { $g = Test-GipFolder $p; if ($g) { return $g } }
    return $null
}

function Format-Arg([string]$Name, [string]$Value) {
    <# --name="value", safe for the Windows command line (a trailing \ would escape the quote). #>
    $v = $Value.Replace('"', '')
    if ($v.EndsWith('\')) { $v += '.' }
    return "--$Name=`"$v`""
}

function Start-Gip([string[]]$Arguments) {
    $all = @("`"$($script:Gip.Script)`"", '--nocopyright', '--encoding-console-out=UTF-8')
    if ($env:IPLAYER_DOWNLOADER_PROFILE) { $all += (Format-Arg 'profile-dir' $script:ProfileDir) }
    $all += $Arguments
    return [IpCore.Runner]::Start($script:Gip.Perl, ($all -join ' '), $script:Gip.PathAdd, $script:Gip.Folder)
}

function Show-GipBanner {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.BtnGipFolder.Visibility = 'Collapsed'
    $ui.BtnGipLater.Visibility = 'Collapsed'
    if ($script:Install) { $ui.GipBanner.Visibility = 'Collapsed'; return }
    if (-not $script:Gip) {
        $ui.TxtGipBanner.Text = "get_iplayer isn't installed on this PC. It's the free program that does the downloading: the app can fetch it from get_iplayer's own page and install it for you."
        $ui.BtnGipInstall.Content = 'Install get_iplayer'
        $ui.BtnGipFolder.Visibility = 'Visible'
        $ui.GipBanner.Visibility = 'Visible'
        return
    }
    $latest = $script:Settings.LatestGip
    if ($latest -and -not $script:BannerLater -and [IpCore.Version]::Parse($latest) -gt [IpCore.Version]::Parse($script:Gip.Version)) {
        $ui.TxtGipBanner.Text = "A newer get_iplayer is out: $latest (this PC has $($script:Gip.Version)). Newer versions keep up with changes at the BBC."
        $ui.BtnGipInstall.Content = 'Update get_iplayer'
        $ui.BtnGipLater.Visibility = 'Visible'
        $ui.GipBanner.Visibility = 'Visible'
        return
    }
    $ui.GipBanner.Visibility = 'Collapsed'
}

function Start-UpdateCheck([switch]$Now) {
    <# Once a day: is there a newer get_iplayer on GitHub? #>
    if ($script:UpdateFetch) { return }
    if (-not $Now) {
        if ($script:Settings.CheckUpdates -ne 'True' -or -not $script:Gip) { return }
        $last = [datetime]::MinValue
        if ($script:Settings.LastUpdateCheck) { [void][datetime]::TryParse($script:Settings.LastUpdateCheck, [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$last) }
        if (((Get-Date) - $last).TotalHours -lt 20) { return }
    }
    $script:UpdateFetch = [IpCore.Fetch]::Text_($script:ReleaseApi)
}

function Complete-UpdateCheck($Fetch) {
    if ($Fetch.Error) { Write-AppLog "Update check: $($Fetch.Error)"; return }
    try {
        $rel = $Fetch.Text | ConvertFrom-Json
        $tag = [string]$rel.tag_name
        if ($tag) {
            $script:Settings.LatestGip = $tag.TrimStart('v')
            $script:Settings.LastUpdateCheck = (Get-Date).ToString('s', [Globalization.CultureInfo]::InvariantCulture)
            Save-AppSetting
            Show-GipBanner
        }
    } catch { Write-AppLog "Update check: $($_.Exception.Message)" }
}

function Test-Busy { return [bool](@($script:Jobs | Where-Object { $_.Active -or ($_.Runner -and -not $_.Runner.Done) }).Count) }

function Start-GipInstall {
    <# Fetches get_iplayer's Windows installer from its GitHub page, checks it, and starts it. #>
    if ($script:Install) { return }
    if (Test-Busy) { [void](Show-AppMessage 'Please wait for the downloads to finish (or stop them) first: get_iplayer can''t be updated while it''s downloading.'); return }
    $what = if ($script:Gip) { 'update get_iplayer to the newest version' } else { 'install get_iplayer' }
    $ok = Show-AppMessage "This will $what. The app fetches the installer (about 40 MB) from get_iplayer's own page on GitHub, checks it, and starts it. Windows will ask if it can make changes to this PC; then follow the installer's steps (the usual choices are fine)." -YesText 'Go ahead' -NoText 'Cancel'
    if (-not $ok) { return }
    $script:Install = @{ Stage = 'api'; Fetch = [IpCore.Fetch]::Text_($script:ReleaseApi) }
    Show-GipBanner
    Show-Work 'Finding the newest get_iplayer...'
}

function Update-Install {
    $i = $script:Install
    if (-not $i) { return }
    $ui = $script:UI
    switch ($i.Stage) {
        'api' {
            if (-not $i.Fetch.Done) { return }
            if ($i.Fetch.Error) { Stop-Install "get_iplayer's page on GitHub couldn't be reached: $($i.Fetch.Error)"; return }
            try {
                $rel = $i.Fetch.Text | ConvertFrom-Json
                $arch = if ([Environment]::Is64BitOperatingSystem) { 'x64' } else { 'x86' }
                $exe = @($rel.assets) | Where-Object { $_.name -match "windows-$arch-setup\.exe$" } | Select-Object -First 1
                $sha = @($rel.assets) | Where-Object { $exe -and $_.name -eq "$($exe.name).sha256" } | Select-Object -First 1
                if (-not $exe -or -not $sha) { Stop-Install "There's no Windows installer on get_iplayer's newest release ($($rel.tag_name))." -Page $rel.html_url; return }
                if (-not (Test-Path -LiteralPath $script:TempDir)) { New-Item -ItemType Directory -Path $script:TempDir -Force | Out-Null }
                $i.Version = ([string]$rel.tag_name).TrimStart('v')
                $i.Page = $rel.html_url
                $i.Exe = Join-Path $script:TempDir ([IO.Path]::GetFileName([string]$exe.name))
                $i.Fetch = [IpCore.Fetch]::File_([string]$exe.browser_download_url, $i.Exe)
                $i.Sha = [IpCore.Fetch]::Text_([string]$sha.browser_download_url)
                $i.Stage = 'exe'
            } catch { Stop-Install "get_iplayer's release details couldn't be read: $($_.Exception.Message)" }
        }
        'exe' {
            $f = $i.Fetch
            if (-not $f.Done) {
                $pc = if ($f.Size -gt 0) { ' ' + [int](100 * $f.Got / $f.Size) + '%' } else { '' }
                $ui.WorkLabel.Text = "Downloading the get_iplayer $($i.Version) installer...$pc"
                return
            }
            if (-not $i.Sha.Done) { return }
            if ($f.Error) { Stop-Install "The installer couldn't be downloaded: $($f.Error)" -Page $i.Page; return }
            if ($i.Sha.Error) { Stop-Install "The installer's check file couldn't be downloaded: $($i.Sha.Error)" -Page $i.Page; return }
            $want = (($i.Sha.Text.Trim() -split '\s+')[0]).ToLowerInvariant()
            $have = [IpCore.Fetch]::Sha256($i.Exe)
            if ($want -ne $have) {
                Remove-Item -LiteralPath $i.Exe -Force -ErrorAction SilentlyContinue
                Stop-Install "The downloaded installer didn't match get_iplayer's own check (SHA-256), so it wasn't started. Try again later." -Page $i.Page
                return
            }
            Write-AppLog "get_iplayer $($i.Version) installer checked ($have), starting it"
            try { $i.Proc = Start-Process -FilePath $i.Exe -PassThru }
            catch { Stop-Install "The installer didn't start: $($_.Exception.Message)" -Page $i.Page; return }
            $i.Stage = 'run'
            $ui.WorkLabel.Text = "The get_iplayer $($i.Version) installer is open. Follow its steps; the app carries on when it's finished."
        }
        'run' {
            if (-not $i.Proc.HasExited) { return }
            Remove-Item -LiteralPath $i.Exe -Force -ErrorAction SilentlyContinue
            $script:Install = $null
            Hide-Work
            $was = $script:Gip
            $script:Gip = Find-Gip
            if ($script:Gip -and (-not $was -or $script:Gip.Version -ne $was.Version)) {
                Set-Status "get_iplayer $($script:Gip.Version) is ready." 'Good'
                $script:Settings.LatestGip = $i.Version; Save-AppSetting
                Show-Summary
                if (-not $script:Lists['tv'].Count) { Start-Listing 'tv' }
                if (-not $script:Lists['radio'].Count) { Start-Listing 'radio' }
                Read-History; Update-Marks; Update-Tabs; Show-List
            } elseif ($script:Gip) {
                Set-Status "get_iplayer is still $($script:Gip.Version) (the installer was closed before it finished?)." 'Warn'
            } else {
                Set-Status "get_iplayer still isn't there: the installer was closed before it finished, or put it somewhere else (use I have it somewhere else...)." 'Warn'
            }
            Show-GipBanner
        }
    }
}

function Stop-Install([string]$Why, [string]$Page) {
    $script:Install = $null
    Hide-Work
    Write-AppLog "Install: $Why"
    Show-GipBanner
    $go = Show-AppMessage "$Why`n`nYou can also get get_iplayer yourself from its page on GitHub." -YesText 'Open the page' -NoText 'Close'
    if ($go) { Open-Web $(if ($Page) { $Page } else { 'https://github.com/get-iplayer/get_iplayer_win32/releases/latest' }) }
}

function Select-GipFolder {
    $d = New-Object HomeTools.FolderDialog
    $d.Description = 'Pick the folder get_iplayer is in (the one with get_iplayer.pl in it)'
    if ($d.ShowDialog() -ne 'OK') { return }
    $g = Test-GipFolder $d.SelectedPath
    if (-not $g) { [void](Show-AppMessage "There's no get_iplayer (get_iplayer.pl, and Perl to run it) in $($d.SelectedPath)."); return }
    $script:Settings.GipFolder = $d.SelectedPath; Save-AppSetting
    $script:Gip = $g
    Set-Status "Using get_iplayer $($g.Version) in $($g.Folder)." 'Good'
    Show-GipBanner; Show-Summary
    Start-Listing 'tv'; Start-Listing 'radio'
    Read-History; Update-Marks; Update-Tabs; Show-List
}
#endregion GET_IPLAYER

#region LISTS
# ---------------------------------------------------------------------------
#  The programme lists, the episode lists, following and the download history
# ---------------------------------------------------------------------------
$script:Lists     = @{ tv = (New-Object 'Collections.Generic.List[IpCore.Prog]'); radio = (New-Object 'Collections.Generic.List[IpCore.Prog]') }
$script:ListRun   = @{}
$script:ListDone  = @{}
$script:Episodes  = New-Object 'Collections.Generic.List[IpCore.Prog]'
$script:EpTitle   = ''
$script:Hist      = New-Object 'Collections.Generic.List[IpCore.Prog]'
$script:GotPids   = New-Object 'Collections.Generic.HashSet[string]'
$script:Follows   = New-Object 'Collections.Generic.List[string]'   # "tv|Gardeners' World"
$script:Jobs      = New-Object 'Collections.ObjectModel.ObservableCollection[IpCore.Job]'
$script:Tab       = 'TV'

function Start-Listing([string]$Kind, [switch]$Fresh) {
    <# Gets the list of TV or radio programmes from get_iplayer (it keeps it for 4 hours). #>
    if ($script:FakeDir) {
        $f = Join-Path $script:FakeDir "$Kind.txt"
        if (Test-Path -LiteralPath $f) { Set-Listing $Kind ([IpCore.Catalogue]::Parse([IO.File]::ReadAllLines($f, [Text.Encoding]::UTF8), $Kind)) }
        return
    }
    if (-not $script:Gip -or $script:ListRun[$Kind]) { return }
    $a = @("--type=$Kind", (Format-Arg 'listformat' ([IpCore.Catalogue]::ListFormat)), '.*')
    if ($Fresh) { $a += '--refresh' }
    $script:ListRun[$Kind] = Start-Gip $a
    Show-Busy
}

function Complete-Listing([string]$Kind, $Runner) {
    $script:ListRun.Remove($Kind)
    $out = $Runner.Output()
    $list = [IpCore.Catalogue]::Parse($out, $Kind)
    $word = if ($Kind -eq 'tv') { 'TV' } else { 'radio' }
    if (-not $list.Count) {
        $why = ($out | Where-Object { $_ -match '^(ERROR|WARNING):' } | Select-Object -Last 2) -join ' '
        if (-not $why -and $Runner.Error) { $why = $Runner.Error }
        Write-AppLog "Listing $Kind ($($Runner.ExitCode)): $((@($out) | Select-Object -Last 8) -join ' / ')"
        Set-Status "The $word programme list couldn't be fetched. $why Check the internet connection, then press Refresh." 'Bad'
        $script:ListDone[$Kind] = $true
        Show-List
        return
    }
    Set-Listing $Kind $list
    Set-Status ('{0:N0} {1} programmes.' -f $list.Count, $word)
}

function Set-Listing([string]$Kind, $List) {
    $script:Lists[$Kind] = $List
    $script:ListDone[$Kind] = $true
    Update-Marks
    Update-Tabs
    Show-Summary
    if ($script:Tab -in 'TV', 'Radio', 'Following') { Show-List }
    if ($script:ListDone['tv'] -and $script:ListDone['radio'] -and -not $script:AutoDone) {
        $script:AutoDone = $true
        if ($script:Settings.AutoFollow -eq 'True' -and $script:Follows.Count) { Get-NewFollowed -Quiet }
    }
}

function Read-History {
    try { $script:Hist = [IpCore.History]::Read((Join-Path $script:ProfileDir 'download_history')) }
    catch { Write-AppLog "download_history couldn't be read: $($_.Exception.Message)" }
    $script:GotPids.Clear()
    foreach ($h in $script:Hist) { [void]$script:GotPids.Add($h.Pid) }
}

function Get-AllProgs {
    $all = New-Object 'Collections.Generic.List[IpCore.Prog]'
    $all.AddRange($script:Lists['tv']); $all.AddRange($script:Lists['radio']); $all.AddRange($script:Episodes)
    return , $all
}

function Update-Marks {
    <# GOT IT, IN QUEUE and following marks on every programme. #>
    $queued = New-Object 'Collections.Generic.HashSet[string]'
    foreach ($j in $script:Jobs) { if (-not $j.Finished) { [void]$queued.Add($j.Pid) } }
    $follow = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($f in $script:Follows) { [void]$follow.Add($f) }
    foreach ($p in (Get-AllProgs)) {
        $p.Got = $script:GotPids.Contains($p.Pid)
        $p.Queued = $queued.Contains($p.Pid)
        $p.Following = $follow.Contains("$($p.Kind)|$($p.Brand)")
    }
}

function Read-Follows {
    $script:Follows.Clear()
    if (-not (Test-Path -LiteralPath $script:FollowPath)) { return }
    try { foreach ($f in @(Get-Content -LiteralPath $script:FollowPath -Raw -Encoding UTF8 | ConvertFrom-Json)) { if ($f) { $script:Follows.Add([string]$f) } } }
    catch { Write-AppLog "following.json couldn't be read: $($_.Exception.Message)" }
}

function Save-Follows {
    try { ConvertTo-Json -InputObject @($script:Follows | Sort-Object) | Set-Content -LiteralPath $script:FollowPath -Encoding UTF8 }
    catch { Write-AppLog "following.json couldn't be saved: $($_.Exception.Message)"; Set-Status "The programmes you follow couldn't be saved: $($_.Exception.Message)" 'Bad' }
}

function Get-FollowItems {
    $keys = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $pick = $script:UI.LstFollow.SelectedItem
    if ($pick -and $pick.Key) { [void]$keys.Add($pick.Key) } else { foreach ($f in $script:Follows) { [void]$keys.Add($f) } }
    $list = New-Object 'Collections.Generic.List[IpCore.Prog]'
    foreach ($k in 'tv', 'radio') { foreach ($p in $script:Lists[$k]) { if ($keys.Contains("$($p.Kind)|$($p.Brand)")) { $list.Add($p) } } }
    return , $list
}

function Show-FollowChips {
    $ui = $script:UI
    $keep = if ($ui.LstFollow.SelectedItem) { $ui.LstFollow.SelectedItem.Key } else { '' }
    $items = @([pscustomobject]@{ Key = ''; Name = 'All' }) + @($script:Follows | Sort-Object { ($_ -split '\|', 2)[1] } | ForEach-Object {
        $kk, $nn = $_ -split '\|', 2
        [pscustomobject]@{ Key = $_; Name = $(if ($kk -eq 'radio') { "$nn (radio)" } else { $nn }) } })
    $script:ChipsLoading = $true
    $ui.LstFollow.ItemsSource = $items
    $ui.LstFollow.SelectedItem = $items | Where-Object { $_.Key -eq $keep } | Select-Object -First 1
    if (-not $ui.LstFollow.SelectedItem) { $ui.LstFollow.SelectedIndex = 0 }
    $script:ChipsLoading = $false
}

function Switch-Follow {
    $p = Get-Picked | Select-Object -First 1
    if (-not $p) { return }
    if (-not $p.Kind) { Set-Status "This programme can't be followed (it isn't known whether it's TV or radio)." 'Warn'; return }
    $key = "$($p.Kind)|$($p.Brand)"
    $have = $script:Follows | Where-Object { $_ -eq $key }
    if ($have) { [void]$script:Follows.Remove($have); Set-Status "No longer following $($p.Brand)." }
    else { $script:Follows.Add($key); Set-Status "Following $($p.Brand): its episodes are in the Following tab." 'Good' }
    Save-Follows; Update-Marks; Update-Tabs; Show-FollowChips; Show-Buttons
    if ($script:Tab -eq 'Following') { Show-List }
}

function Remove-Follow {
    $c = $script:UI.LstFollow.SelectedItem
    if (-not $c -or -not $c.Key) { Set-Status 'Pick a programme above the list first (not All).' 'Warn'; return }
    [void]$script:Follows.Remove($c.Key)
    Save-Follows; Update-Marks; Update-Tabs; Show-FollowChips; Show-List
    Set-Status "No longer following $(($c.Key -split '\|', 2)[1])."
}

function Get-NewFollowed([switch]$Quiet) {
    $new = @((Get-FollowItems) | Where-Object { -not $_.Got -and -not $_.Queued })
    if (-not $new.Count) { if (-not $Quiet) { Set-Status "There's nothing new: you've got every episode of the programmes you follow." 'Good' }; return }
    Add-Download $new
    Set-Status ('{0} new episode{1} of the programmes you follow added to Downloads.' -f $new.Count, $(if ($new.Count -eq 1) { '' } else { 's' })) 'Good'
}

function Start-Episodes {
    <# Every episode of the picked programme's series that the BBC has now. #>
    $p = Get-Picked | Select-Object -First 1
    if (-not $p) { return }
    if (-not $script:Gip -and -not $script:FakeDir) { Set-Status "get_iplayer isn't installed yet." 'Warn'; return }
    if ($script:EpJob) { Set-Status 'Still finding episodes: one moment.' 'Warn'; return }
    $script:EpJob = @{ Stage = 'info'; Title = $p.Brand; Fetch = [IpCore.Fetch]::Text_("https://www.bbc.co.uk/programmes/$($p.Pid).json"); Pid = $p.Pid; Kind = $p.Kind }
    Show-Busy
}

function Start-Link {
    $t = Read-AppText "Paste the web address of a BBC iPlayer or BBC Sounds programme: one episode, or a whole series (for example https://www.bbc.co.uk/iplayer/episodes/...)." -Title 'Get from a link' -YesText 'Find it'
    if ($null -eq $t -or -not $t.Trim()) { return }
    $code = [IpCore.Catalogue]::PidFromLink($t)
    if (-not $code) { [void](Show-AppMessage "That doesn't look like a BBC iPlayer or BBC Sounds programme address. It should have /iplayer/episode/, /iplayer/episodes/, /sounds/play/, /sounds/series/ or /programmes/ in it."); return }
    if (-not $script:Gip -and -not $script:FakeDir) { Set-Status "get_iplayer isn't installed yet." 'Warn'; return }
    if ($script:EpJob) { Set-Status 'Still finding episodes: one moment.' 'Warn'; return }
    $script:EpJob = @{ Stage = 'list'; Title = 'the link'; Pid = $code; Link = $true; Kind = '' }
    Start-EpisodeList
}

function Start-EpisodeList {
    $j = $script:EpJob
    if ($script:FakeDir) {
        $f = Join-Path $script:FakeDir 'episodes.txt'
        $j.Lines = if (Test-Path -LiteralPath $f) { [IO.File]::ReadAllLines($f, [Text.Encoding]::UTF8) } else { @() }
        $j.Stage = 'done'
        return
    }
    $a = @((Format-Arg 'pid' $j.Pid), '--pid-recursive-list')
    if ($j.Kind) { $a += "--pid-recursive-type=$($j.Kind)" }
    $j.Runner = Start-Gip $a
    $j.Stage = 'list'
    Show-Busy
}

function Update-Episodes {
    $j = $script:EpJob
    if (-not $j) { return }
    if ($j.Stage -eq 'info') {
        if (-not $j.Fetch.Done) { return }
        # The series' top level (the "brand"), so the list has every series, not just this one.
        if (-not $j.Fetch.Error) {
            try {
                $doc = ($j.Fetch.Text | ConvertFrom-Json).programme
                $top = $doc; $guard = 0
                while ($top.parent -and $top.parent.programme -and $guard -lt 6) { $top = $top.parent.programme; $guard++ }
                if ($top -and $top.pid -and $top.pid -ne $doc.pid) { $j.Pid = [string]$top.pid; if ($top.title) { $j.Title = [string]$top.title } }
            } catch { Write-AppLog "Episodes info: $($_.Exception.Message)" }
        } else { Write-AppLog "Episodes info: $($j.Fetch.Error)" }
        Start-EpisodeList
        return
    }
    if ($j.Stage -eq 'list') {
        if (-not $j.Runner.Done) { return }
        $j.Lines = $j.Runner.Output()
        $j.Stage = 'done'
    }
    if ($j.Stage -ne 'done') { return }
    $script:EpJob = $null
    $known = [IpCore.Catalogue]::ByPid((Get-AllProgs))
    $eps = [IpCore.Catalogue]::ParseEpisodes([string[]]$j.Lines, $known)
    Show-Busy
    if (-not $eps.Count) {
        $why = (@($j.Lines) | Where-Object { $_ -match '^(ERROR|WARNING):' } | Select-Object -Last 1)
        Write-AppLog "Episodes of $($j.Pid): $((@($j.Lines) | Select-Object -Last 6) -join ' / ')"
        Set-Status "No episodes found for $($j.Title) that can be downloaded now. $why" 'Warn'
        return
    }
    if ($j.Link -and $eps.Count -eq 1) {
        Add-Download @($eps[0])
        return
    }
    $script:Episodes = $eps
    $first = $eps[0]
    $script:EpTitle = if ($j.Link) { $first.Brand } else { $j.Title }
    Update-Marks
    $script:Tab = 'Episodes'
    Update-Tabs
    Show-List
    Set-Status ('{0} episode{1} of {2} that can be downloaded now.' -f $eps.Count, $(if ($eps.Count -eq 1) { '' } else { 's' }), $script:EpTitle)
}
#endregion LISTS

#region DOWNLOADS
# ---------------------------------------------------------------------------
#  The download queue
# ---------------------------------------------------------------------------
$script:TvQualities = [ordered]@{ fhd = 'The best there is (up to 1080p)'; hd = 'HD (720p)'; sd = 'Standard (540p, smaller files)'; web = 'Small (396p)' }
$script:TvQualityList = @{ fhd = 'fhd,hd,sd,web,mobile'; hd = 'hd,sd,web,mobile'; sd = 'sd,web,mobile'; web = 'web,mobile' }
$script:RadioQualities = [ordered]@{ high = 'The best there is (320k)'; std = 'Standard (128k)'; med = 'Small (96k)' }
$script:RadioQualityList = @{ high = 'high,std,med,low'; std = 'std,med,low'; med = 'med,low' }

function Get-Picked { return @($script:UI.LstProgs.SelectedItems | Where-Object { $_ -is [IpCore.Prog] }) }

function Add-Download([object[]]$Progs, [switch]$Again) {
    $added = 0; $had = 0; $first = $null
    foreach ($p in $Progs) {
        if (-not $p) { continue }
        $same = @($script:Jobs | Where-Object { $_.Pid -eq $p.Pid })
        if ($same | Where-Object { -not $_.Finished }) { continue }
        if ($p.Got -and -not $Again) { $had++; continue }
        foreach ($s in $same) { [void]$script:Jobs.Remove($s) }
        $j = New-Object IpCore.Job
        $j.Prog = $p; $j.Pid = $p.Pid; $j.Again = [bool]$Again
        $script:Jobs.Add($j)
        $p.Queued = $true
        $added++
        if (-not $first) { $first = $p }
    }
    if ($added) {
        Save-Queue
        $name = if ($added -eq 1) { $first.Name } else { "$added programmes" }
        Set-Status "$name added to Downloads." 'Good'
        Start-NextJobs
    }
    if ($had) {
        $msg = if ($had -eq 1 -and -not $added) { "You've already got that one. To get it again, use Download again in the Downloaded tab." } else { "$had you've already got were left out (Download again in the Downloaded tab gets one again)." }
        Set-Status $(if ($added) { "$($script:UI.TxtStatus.Text) $msg" } else { $msg }) 'Warn'
    }
    Update-Tabs; Show-JobState
}

function Start-NextJobs {
    if (-not $script:Gip -or $script:Install) { return }
    $max = [Math]::Max(1, [Math]::Min(3, [int]$script:Settings.AtOnce))
    $running = @($script:Jobs | Where-Object { $_.Runner }).Count
    foreach ($j in @($script:Jobs | Where-Object { $_.State -eq 'Waiting' -and -not $_.Runner })) {
        if ($running -ge $max) { break }
        Start-OneJob $j
        $running++
    }
}

function Start-OneJob([IpCore.Job]$Job) {
    $p = $Job.Prog
    $folder = Get-Folder $p.Kind
    try { if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null } }
    catch { $Job.State = 'Failed'; $Job.Detail = "The folder $folder couldn't be made: $($_.Exception.Message)"; return }
    $a = @((Format-Arg 'pid' $p.Pid), (Format-Arg 'output' $folder), '--logprogress')
    if ($p.Kind -in 'tv', 'radio') { $a += "--type=$($p.Kind)" }
    if ($script:Settings.SubFolder -eq 'True') { $a += '--subdir' }
    $tq = $script:TvQualityList[$script:Settings.TvQuality]; if (-not $tq) { $tq = $script:TvQualityList.fhd }
    $rq = $script:RadioQualityList[$script:Settings.RadioQuality]; if (-not $rq) { $rq = $script:RadioQualityList.high }
    $a += "--tv-quality=$tq"; $a += "--radio-quality=$rq"
    if ($script:Settings.Subtitles -eq 'True') { $a += '--subtitles'; if ($script:Settings.SubsEmbed -eq 'True') { $a += '--subs-embed' } }
    if ($Job.Again) { $a += '--force'; $a += '--overwrite' }
    $Job.Folder = $folder
    $Job.Started = Get-Date
    $Job.Detail = 'Starting...'
    $Job.State = 'Downloading'
    $Job.Runner = Start-Gip $a
    Write-AppLog "Download $($p.Pid) ($($p.Name) - $($p.Episode)) to $folder"
}

function Update-Downloads {
    foreach ($j in @($script:Jobs)) {
        $r = $j.Runner
        if (-not $r) { continue }
        foreach ($l in $r.Take()) { $j.Read($l) }
        if ($r.Done) { foreach ($l in $r.Take()) { $j.Read($l) }; Complete-OneJob $j }
    }
}

function Complete-OneJob([IpCore.Job]$Job) {
    $r = $Job.Runner
    $Job.Runner = $null
    $p = $Job.Prog
    if ($Job.Cancelled) {
        $Job.State = 'Stopped'; $Job.Detail = 'Stopped'; $Job.Percent = 0
        Remove-Partial $Job
    } else {
        Read-History
        $h = $script:Hist | Where-Object { $_.Pid -eq $Job.Pid } | Select-Object -First 1
        $fresh = $h -and $h.GotAt -ge $Job.Started.AddMinutes(-2)
        if ($h -and $h.FileThere -and ($fresh -or $Job.AlreadyGot)) {
            $Job.File = $h.File
            $Job.State = 'Done'; $Job.Percent = 100
            if ($fresh) {
                $size = try { [IpCore.Format]::Size((Get-Item -LiteralPath $h.File).Length / 1MB) } catch { '' }
                $Job.Detail = (@('Done', $size, $p.Length) | Where-Object { $_ }) -join '  ·  '
            } else { $Job.Detail = "You already had this (downloaded $([IpCore.Format]::Day($h.GotAt)))" }
            $p.Got = $true
        } elseif ($Job.AlreadyGot) {
            $Job.State = 'Done'; $Job.Percent = 100
            $Job.Detail = "You've already downloaded this (Downloaded tab), but the file has moved or gone. Use Download again there to get it again."
            $p.Got = $true
        } else {
            $Job.State = 'Failed'; $Job.Percent = 0
            $Job.Detail = if ($Job.LastProblem) { $Job.LastProblem } elseif ($r.Error) { "get_iplayer didn't start: $($r.Error)" } else { "It didn't download (get_iplayer stopped with code $($r.ExitCode)). What happened shows why." }
            Remove-Partial $Job
            Write-AppLog "Failed $($Job.Pid): $((@($Job.Log) | Select-Object -Last 6) -join ' / ')"
        }
    }
    $p.Queued = $false
    foreach ($q in (Get-AllProgs)) { if ($q.Pid -eq $Job.Pid -and $q -ne $p) { $q.Got = $p.Got; $q.Queued = $false } }
    if ($Job.State -eq 'Done') { Set-Status "Downloaded: $($p.Name)$(if ($Job.Episode) { ' - ' + $Job.Episode })" 'Good' }
    elseif ($Job.State -eq 'Failed') { Set-Status "$($p.Name) didn't download: $($Job.Detail)" 'Bad' }
    Save-Queue
    Update-Tabs
    if ($script:Tab -eq 'Downloaded') { Show-List }
    Start-NextJobs
    Show-JobState
}

function Remove-Partial([IpCore.Job]$Job) {
    <# The half-done files of a stopped or failed download (get_iplayer names them with the programme's id). #>
    if (-not $Job.Folder -or -not (Test-Path -LiteralPath $Job.Folder)) { return }
    Start-Sleep -Milliseconds 300
    # Never a finished .mp4 / .m4a / .srt: only get_iplayer's working files (.partial., .raw., the
    # separate picture and sound streams it saves as .ts with a .txt list beside them).
    $working = '.ts', '.txt', '.m4s', '.part', '.tmp'
    try {
        $dirs = New-Object Collections.Generic.HashSet[string]
        Get-ChildItem -LiteralPath $Job.Folder -Recurse -Depth 1 -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -like "*$($Job.Pid)*" -and ($_.Name -like '*.partial.*' -or $_.Name -like '*.raw.*' -or $working -contains $_.Extension.ToLowerInvariant()) } |
            ForEach-Object {
                [void]$dirs.Add($_.DirectoryName)
                try { Remove-Item -LiteralPath $_.FullName -Force } catch { Write-AppLog "Couldn't remove $($_.FullName)" }
            }
        # The programme's own folder, if this download made it and it's empty now.
        foreach ($d in $dirs) {
            if ($d.TrimEnd('\') -ne $Job.Folder.TrimEnd('\') -and -not (Get-ChildItem -LiteralPath $d -Force -ErrorAction SilentlyContinue)) {
                Remove-Item -LiteralPath $d -Force -ErrorAction SilentlyContinue
            }
        }
    } catch { Write-AppLog "Partial clean-up: $($_.Exception.Message)" }
}

function Get-PickedJob { return @($script:UI.LstJobs.SelectedItems | Where-Object { $_ -is [IpCore.Job] }) }

function Stop-Jobs([switch]$AndRemove) {
    foreach ($j in (Get-PickedJob)) {
        if ($j.Runner -and -not $j.Runner.Done) { $j.Cancelled = $true; $j.Detail = 'Stopping...'; $j.Runner.Kill() }
        elseif ($j.State -eq 'Waiting') { $j.State = 'Stopped'; $j.Detail = 'Stopped'; $j.Prog.Queued = $false; if ($AndRemove) { [void]$script:Jobs.Remove($j) } }
        elseif ($AndRemove -and $j.Finished) { [void]$script:Jobs.Remove($j) }
    }
    Save-Queue; Update-Tabs; Show-JobState
}

function Restart-Jobs {
    foreach ($j in (Get-PickedJob)) {
        if ($j.State -notin 'Failed', 'Stopped') { continue }
        $i = $script:Jobs.IndexOf($j)
        $n = New-Object IpCore.Job
        $n.Prog = $j.Prog; $n.Pid = $j.Pid; $n.Again = $j.Again
        $script:Jobs[$i] = $n
        $n.Prog.Queued = $true
    }
    Save-Queue; Start-NextJobs; Update-Tabs; Show-JobState
}

function Clear-Finished {
    foreach ($j in @($script:Jobs | Where-Object { $_.Finished })) { [void]$script:Jobs.Remove($j) }
    Save-Queue; Show-JobState
}

function Show-JobLog {
    $j = Get-PickedJob | Select-Object -First 1
    if (-not $j) { return }
    $text = if ($j.Log.Count) { ($j.Log -join "`r`n") } else { "get_iplayer hasn't said anything yet." }
    Show-LongText "What happened: $($j.Name)" $text
}

function Open-JobFile([switch]$Folder) {
    $j = Get-PickedJob | Select-Object -First 1
    if (-not $j) { return }
    if ($j.File -and (Test-Path -LiteralPath $j.File)) {
        if ($Folder) { Start-Process explorer.exe "/select,`"$($j.File)`"" } else { Start-Process -FilePath $j.File }
    } elseif ($Folder -and $j.Folder -and (Test-Path -LiteralPath $j.Folder)) { Start-Process explorer.exe "`"$($j.Folder)`"" }
    else { Set-Status "The file isn't there (it may have been moved or deleted)." 'Warn' }
}

function Open-ProgFile([switch]$Folder) {
    $p = Get-Picked | Select-Object -First 1
    if (-not $p) { return }
    if ($p.FileThere) {
        if ($Folder) { Start-Process explorer.exe "/select,`"$($p.File)`"" } else { Start-Process -FilePath $p.File }
    } else { Set-Status "The file isn't there any more ($($p.File)). Download again gets it again." 'Warn' }
}

function Save-Queue {
    $keep = @($script:Jobs | Where-Object { -not $_.Finished } | ForEach-Object {
        $p = $_.Prog
        [ordered]@{ Pid = $p.Pid; Kind = $p.Kind; Name = $p.Name; Episode = $p.Episode; Channel = $p.Channel; ThumbUrl = $p.ThumbUrl; Desc = $p.Desc; Seconds = $p.Seconds; Again = $_.Again }
    })
    try { ConvertTo-Json -InputObject $keep -Depth 3 | Set-Content -LiteralPath $script:QueuePath -Encoding UTF8 }
    catch { Write-AppLog "queue.json couldn't be saved: $($_.Exception.Message)" }
}

function Read-Queue {
    if (-not (Test-Path -LiteralPath $script:QueuePath)) { return }
    try {
        foreach ($q in @(Get-Content -LiteralPath $script:QueuePath -Raw -Encoding UTF8 | ConvertFrom-Json)) {
            if (-not $q -or -not [IpCore.Catalogue]::IsPid([string]$q.Pid)) { continue }
            $p = New-Object IpCore.Prog
            $p.Pid = $q.Pid; $p.Kind = [string]$q.Kind; $p.Name = [string]$q.Name; $p.Episode = [string]$q.Episode; $p.Channel = [string]$q.Channel
            $p.ThumbUrl = [string]$q.ThumbUrl; $p.Desc = [string]$q.Desc; $p.Seconds = [int]$q.Seconds; $p.Queued = $true
            $j = New-Object IpCore.Job
            $j.Prog = $p; $j.Pid = $p.Pid; $j.Again = [bool]$q.Again
            $script:Jobs.Add($j)
        }
    } catch { Write-AppLog "queue.json couldn't be read: $($_.Exception.Message)" }
}

function Show-JobState {
    $ui = $script:UI
    if (-not $ui) { return }
    $wait = @($script:Jobs | Where-Object { $_.State -eq 'Waiting' }).Count
    $act = @($script:Jobs | Where-Object { $_.Active }).Count
    $done = @($script:Jobs | Where-Object { $_.State -eq 'Done' }).Count
    $bits = @()
    if ($act) { $bits += "$act downloading" }
    if ($wait) { $bits += "$wait waiting" }
    if ($done) { $bits += "$done done" }
    $ui.TxtJobsCount.Text = $bits -join '  ·  '
    $ui.TxtNoJobs.Visibility = if ($script:Jobs.Count) { 'Collapsed' } else { 'Visible' }
    $pick = @(Get-PickedJob)
    $one = $pick | Select-Object -First 1
    $ui.BtnStop.IsEnabled = [bool]($pick | Where-Object { -not $_.Finished })
    $ui.BtnRetry.IsEnabled = [bool]($pick | Where-Object { $_.State -in 'Failed', 'Stopped' })
    $ui.BtnWhat.IsEnabled = [bool]$one
    $ui.BtnPlayJob.IsEnabled = [bool]($one -and $one.State -eq 'Done' -and $one.File)
    $ui.BtnShowJob.IsEnabled = [bool]($one -and ($one.File -or $one.Folder))
    $ui.BtnClearDone.IsEnabled = [bool]($script:Jobs | Where-Object { $_.Finished })
    $tq = $script:TvQualities[$script:Settings.TvQuality]; $rq = $script:RadioQualities[$script:Settings.RadioQuality]
    $low = { param($t) if ($t -cmatch '^[A-Z][a-z]') { $t.Substring(0, 1).ToLower() + $t.Substring(1) } else { $t } }
    $ui.TxtQuality.Text = "TV: $(& $low $tq)$(if ($script:Settings.Subtitles -eq 'True') { ', with subtitles' })  ·  Radio: $(& $low $rq)"
}
#endregion DOWNLOADS

#region VIEW
# ---------------------------------------------------------------------------
#  What's on screen
# ---------------------------------------------------------------------------
function Update-Tabs {
    $ui = $script:UI
    if (-not $ui) { return }
    $tabs = New-Object Collections.Generic.List[object]
    $tabs.Add([pscustomobject]@{ Key = 'TV'; Name = 'TV'; Count = $(if ($script:Lists['tv'].Count) { '{0:N0}' -f $script:Lists['tv'].Count } else { '' }) })
    $tabs.Add([pscustomobject]@{ Key = 'Radio'; Name = 'Radio'; Count = $(if ($script:Lists['radio'].Count) { '{0:N0}' -f $script:Lists['radio'].Count } else { '' }) })
    if ($script:Episodes.Count) { $tabs.Add([pscustomobject]@{ Key = 'Episodes'; Name = 'Episodes'; Count = '{0:N0}' -f $script:Episodes.Count }) }
    $new = @((Get-FollowItems) | Where-Object { -not $_.Got }).Count
    $tabs.Add([pscustomobject]@{ Key = 'Following'; Name = 'Following'; Count = $(if ($new) { "$new new" } elseif ($script:Follows.Count) { [string]$script:Follows.Count } else { '' }) })
    $tabs.Add([pscustomobject]@{ Key = 'Downloaded'; Name = 'Downloaded'; Count = $(if ($script:Hist.Count) { '{0:N0}' -f $script:Hist.Count } else { '' }) })
    if (-not ($tabs | Where-Object { $_.Key -eq $script:Tab })) { $script:Tab = 'TV' }
    $script:TabsLoading = $true
    $ui.LstTabs.ItemsSource = $tabs
    $ui.LstTabs.SelectedItem = $tabs | Where-Object { $_.Key -eq $script:Tab } | Select-Object -First 1
    $script:TabsLoading = $false
}

function Get-TabItems {
    switch ($script:Tab) {
        'TV'         { return , $script:Lists['tv'] }
        'Radio'      { return , $script:Lists['radio'] }
        'Episodes'   { return , $script:Episodes }
        'Following'  { return , (Get-FollowItems) }
        'Downloaded' { return , $script:Hist }
    }
    return , (New-Object 'Collections.Generic.List[IpCore.Prog]')
}

function Set-Channels {
    <# The channel list for this tab. #>
    $ui = $script:UI
    $chs = @('All channels') + @([IpCore.Catalogue]::Channels((Get-TabItems)))
    $script:ChannelsLoading = $true
    $ui.CmbChannel.ItemsSource = $chs
    $ui.CmbChannel.SelectedIndex = 0
    $script:ChannelsLoading = $false
}

function Show-List {
    $ui = $script:UI
    if (-not $ui) { return }
    $items = Get-TabItems
    $ch = if ($ui.CmbChannel.SelectedIndex -gt 0) { [string]$ui.CmbChannel.SelectedItem } else { '' }
    $sort = $script:Settings.Sort
    if ($script:Tab -eq 'Downloaded' -and $sort -eq 'Newest') { $sort = 'Got' }
    if ($script:Tab -eq 'Episodes' -and $sort -eq 'Newest') { $sort = 'Keep' }
    $hide = ($script:Settings.HideGot -eq 'True') -and $script:Tab -ne 'Downloaded'
    $keep = @(Get-Picked | ForEach-Object { $_.Pid })
    $shown = [IpCore.Catalogue]::Filter($items, $ui.TxtFind.Text, $ch, $sort, $hide)
    if ($script:Tab -eq 'Episodes' -and $sort -eq 'Keep') { $shown.Reverse() }   # newest series first
    $ui.LstProgs.ItemsSource = $shown
    if ($keep.Count) { foreach ($p in $shown) { if ($keep -contains $p.Pid) { [void]$ui.LstProgs.SelectedItems.Add($p) } } }
    $word = if ($script:Tab -eq 'Downloaded') { 'download' } elseif ($script:Tab -eq 'Episodes') { 'episode' } else { 'programme' }
    $ui.TxtCount.Text = if ($shown.Count -eq $items.Count) { '{0:N0} {1}{2}' -f $shown.Count, $word, $(if ($shown.Count -eq 1) { '' } else { 's' }) } else { '{0:N0} of {1:N0}' -f $shown.Count, $items.Count }
    $ui.TxtTabNote.Text = switch ($script:Tab) {
        'Episodes'   { "Every episode of $($script:EpTitle) that can be downloaded now" }
        'Downloaded' { "Everything downloaded with get_iplayer on this PC" }
        'Following'  { if ($script:Follows.Count) { 'Every episode of the programmes you follow' } else { '' } }
        default      { '' }
    }
    $ui.TxtTabNote.Visibility = if ($ui.TxtTabNote.Text) { 'Visible' } else { 'Collapsed' }
    $ui.TxtNoItems.Text = if ($shown.Count) { '' }
        elseif (-not $script:Gip -and -not $script:FakeDir) { "get_iplayer isn't installed yet. Use Install get_iplayer at the top, and the programmes show here." }
        elseif ($items.Count) { 'Nothing matches. Try fewer words, All channels, or untick "Hide ones I''ve got".' }
        elseif ($script:Tab -eq 'TV' -and $script:ListRun['tv']) { 'Getting the TV programme list from the BBC... (about half a minute the first time each day)' }
        elseif ($script:Tab -eq 'Radio' -and $script:ListRun['radio']) { 'Getting the radio programme list from the BBC... (about half a minute the first time each day)' }
        elseif ($script:Tab -in 'TV', 'Radio') { 'No programmes yet. Press Refresh to get the list from the BBC.' }
        elseif ($script:Tab -eq 'Following') { if ($script:Follows.Count) { 'None of the programmes you follow have episodes on now.' } else { 'Pick a programme in TV or Radio and press Follow: every episode of it shows here, and Get new ones downloads the ones you haven''t got.' } }
        elseif ($script:Tab -eq 'Downloaded') { 'Nothing downloaded yet. Programmes you download show here.' }
        else { '' }
    $ui.TxtNoItems.Visibility = if ($shown.Count) { 'Collapsed' } else { 'Visible' }
    Show-Buttons
}

function Show-Buttons {
    $ui = $script:UI
    $pick = @(Get-Picked)
    $one = $pick | Select-Object -First 1
    $isDl = $script:Tab -eq 'Downloaded'
    $ui.ProgTools.Visibility = if ($isDl) { 'Collapsed' } else { 'Visible' }
    $ui.DlTools.Visibility = if ($isDl) { 'Visible' } else { 'Collapsed' }
    $ui.FollowBar.Visibility = if ($script:Tab -eq 'Following' -and $script:Follows.Count) { 'Visible' } else { 'Collapsed' }
    $ui.BtnDownloadAll.Visibility = if ($script:Tab -eq 'Episodes') { 'Visible' } else { 'Collapsed' }
    $ui.BtnRefresh.Visibility = if ($script:Tab -in 'TV', 'Radio', 'Following', 'Downloaded') { 'Visible' } else { 'Collapsed' }
    $ui.BtnDownload.IsEnabled = [bool]($pick | Where-Object { -not $_.Queued })
    $ui.BtnEpisodes.IsEnabled = [bool]$one
    $ui.BtnFollow.IsEnabled = [bool]($one -and $one.Kind)
    $ui.TxtFollowWord.Text = if ($one -and $one.Following) { 'Following' } else { 'Follow' }
    $ui.TxtFollowIcon.Text = if ($one -and $one.Following) { [char]0xE735 } else { [char]0xE734 }
    $ui.BtnFollow.ToolTip = if ($one -and $one.Following) { "You follow $($one.Brand): click to stop following it" } else { 'Follow this programme: its episodes show in Following, and Get new ones downloads them' }
    $ui.BtnWatch.IsEnabled = [bool]$one
    $ui.BtnPlay.IsEnabled = [bool]($one -and $one.FileThere)
    $ui.BtnShow.IsEnabled = [bool]($one -and $one.FileThere)
    $ui.BtnAgain.IsEnabled = [bool]$one
    $ui.Details.DataContext = $one
    $ui.Details.Visibility = if ($one) { 'Visible' } else { 'Collapsed' }
    $ui.TxtNoDetails.Visibility = if ($one) { 'Collapsed' } else { 'Visible' }
}

function Show-Summary {
    $ui = $script:UI
    if (-not $ui) { return }
    $bits = @()
    if ($script:Lists['tv'].Count -or $script:Lists['radio'].Count) { $bits += ('{0:N0} TV and {1:N0} radio programmes' -f $script:Lists['tv'].Count, $script:Lists['radio'].Count) }
    if ($script:Gip) { $bits += "get_iplayer $($script:Gip.Version)" } else { $bits += "get_iplayer isn't installed" }
    $ui.TxtSummary.Text = $bits -join '  ·  '
}

function Show-Busy {
    <# The working panel: what's being fetched in the background. #>
    $ui = $script:UI
    if (-not $ui) { return }
    if ($script:Install) { $ui.WorkPanel.Visibility = 'Visible'; return }
    $what = @()
    if ($script:ListRun['tv']) { $what += 'the TV programme list' }
    if ($script:ListRun['radio']) { $what += 'the radio programme list' }
    if ($script:EpJob) { $what += "the episodes of $($script:EpJob.Title)" }
    if ($what.Count) { Show-Work ("Getting {0} from the BBC... (about half a minute the first time each day)" -f ($what -join ' and ')) } else { Hide-Work }
}

function Show-Work([string]$Text) {
    $script:UI.WorkLabel.Text = $Text
    $script:UI.WorkPanel.Visibility = 'Visible'
}
function Hide-Work { $script:UI.WorkPanel.Visibility = 'Collapsed' }

function Open-Web([string]$Url) {
    if ($Url -match '^https?://') { try { Start-Process $Url } catch { Set-Status "The web page couldn't be opened: $($_.Exception.Message)" 'Bad' } }
}

function Update-Work {
    <# The timer: background lists, episodes, downloads, the get_iplayer check and installer. #>
    foreach ($k in @($script:ListRun.Keys)) {
        $r = $script:ListRun[$k]
        if ($r -and $r.Done) { Complete-Listing $k $r; Show-Busy }
    }
    Update-Episodes
    Update-Downloads
    if ($script:UpdateFetch -and $script:UpdateFetch.Done) { $f = $script:UpdateFetch; $script:UpdateFetch = $null; Complete-UpdateCheck $f }
    Update-Install
}
#endregion VIEW

#region SETTINGS
# ---------------------------------------------------------------------------
#  Settings window
# ---------------------------------------------------------------------------
function Show-Settings {
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="700" SizeToContent="Height" ResizeMode="NoResize" ShowInTaskbar="False" WindowStartupLocation="CenterOwner"
        FontFamily="Segoe UI" FontSize="13.5" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <StackPanel Margin="20,16,20,16">
    <Border Style="{StaticResource Card}" Padding="16,12">
      <StackPanel>
        <TextBlock Text="Where downloads go" FontWeight="SemiBold" FontSize="15" Margin="0,0,0,8"/>
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
          <TextBlock Text="TV" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,0,12,0"/>
          <TextBox x:Name="SetTv" Grid.Column="1" Height="32" IsReadOnly="True"/>
          <StackPanel Grid.Column="2" Orientation="Horizontal" Margin="8,0,0,0">
            <Button x:Name="SetTvPick" Content="Change..." Style="{StaticResource Small}"/>
            <Button x:Name="SetTvOpen" Content="Open" Style="{StaticResource Small}" Margin="0"/>
          </StackPanel>
          <TextBlock Grid.Row="1" Text="Radio" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,8,12,0"/>
          <TextBox x:Name="SetRadio" Grid.Row="1" Grid.Column="1" Height="32" Margin="0,8,0,0" IsReadOnly="True"/>
          <StackPanel Grid.Row="1" Grid.Column="2" Orientation="Horizontal" Margin="8,8,0,0">
            <Button x:Name="SetRadioPick" Content="Change..." Style="{StaticResource Small}"/>
            <Button x:Name="SetRadioOpen" Content="Open" Style="{StaticResource Small}" Margin="0"/>
          </StackPanel>
        </Grid>
        <CheckBox x:Name="SetSub" Content="A folder for each programme (Gardeners' World\..., Doctor Who\...)" Margin="0,10,0,0"/>
      </StackPanel>
    </Border>
    <Border Style="{StaticResource Card}" Padding="16,12" Margin="0,12,0,0">
      <StackPanel>
        <TextBlock Text="Quality" FontWeight="SemiBold" FontSize="15" Margin="0,0,0,8"/>
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition/><RowDefinition/></Grid.RowDefinitions>
          <TextBlock Text="TV" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,0,12,0" Width="44"/>
          <ComboBox x:Name="SetTvQ" Grid.Column="1" ToolTip="If a programme isn't there in this quality, the next best one is got"/>
          <TextBlock Grid.Row="1" Text="Radio" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,8,12,0"/>
          <ComboBox x:Name="SetRadioQ" Grid.Row="1" Grid.Column="1" Margin="0,8,0,0" ToolTip="If a programme isn't there in this quality, the next best one is got"/>
        </Grid>
        <CheckBox x:Name="SetSubs" Content="Get the subtitles too, when there are some (a .srt file beside the video)" Margin="0,10,0,0"/>
        <CheckBox x:Name="SetEmbed" Content="Put the subtitles inside the video as well (players can turn them on and off)" Margin="27,6,0,0"/>
        <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
          <TextBlock Text="Downloads at the same time" VerticalAlignment="Center" Margin="0,0,12,0"/>
          <ComboBox x:Name="SetAtOnce" Width="70"><ComboBoxItem Content="1"/><ComboBoxItem Content="2"/><ComboBoxItem Content="3"/></ComboBox>
        </StackPanel>
      </StackPanel>
    </Border>
    <Border Style="{StaticResource Card}" Padding="16,12" Margin="0,12,0,0">
      <StackPanel>
        <TextBlock Text="get_iplayer" FontWeight="SemiBold" FontSize="15" Margin="0,0,0,6"/>
        <TextBlock x:Name="SetGip" TextWrapping="Wrap" Foreground="{Soft}"/>
        <WrapPanel Margin="0,8,0,0">
          <Button x:Name="SetGipPick" Content="Change folder..." Style="{StaticResource Small}"/>
          <Button x:Name="SetGipFind" Content="Find it again" Style="{StaticResource Small}" ToolTip="Forget the picked folder and look in the usual places"/>
          <Button x:Name="SetGipCheck" Content="Check for a newer one now" Style="{StaticResource Small}"/>
          <Button x:Name="SetGipWeb" Content="get_iplayer's website" Style="{StaticResource Small}" Margin="0"/>
        </WrapPanel>
        <CheckBox x:Name="SetUpd" Content="Check for a newer get_iplayer once a day" Margin="0,10,0,0"/>
      </StackPanel>
    </Border>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
      <Button x:Name="SetSave" Content="Save" Style="{StaticResource Accent}" MinWidth="84" IsDefault="True"/>
      <Button x:Name="SetCancel" Content="Cancel" MinWidth="84" Margin="0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@.Replace('STYLES', $script:Styles)
    $w = New-XamlWindow $x $script:Window
    $w.Title = "$script:AppName Settings"
    $f = @{}
    foreach ($n in 'SetTv', 'SetTvPick', 'SetTvOpen', 'SetRadio', 'SetRadioPick', 'SetRadioOpen', 'SetSub', 'SetTvQ', 'SetRadioQ', 'SetSubs', 'SetEmbed', 'SetAtOnce',
                   'SetGip', 'SetGipPick', 'SetGipFind', 'SetGipCheck', 'SetGipWeb', 'SetUpd', 'SetSave', 'SetCancel') { $f[$n] = $w.FindName($n) }
    $s = $script:Settings
    $f.SetTv.Text = Get-Folder 'tv'; $f.SetRadio.Text = Get-Folder 'radio'
    $f.SetSub.IsChecked = $s.SubFolder -eq 'True'
    $tvKeys = @($script:TvQualities.Keys); $radioKeys = @($script:RadioQualities.Keys)
    $f.SetTvQ.ItemsSource = @($script:TvQualities.Values); $f.SetTvQ.SelectedIndex = [Math]::Max(0, [Array]::IndexOf($tvKeys, [string]$s.TvQuality))
    $f.SetRadioQ.ItemsSource = @($script:RadioQualities.Values); $f.SetRadioQ.SelectedIndex = [Math]::Max(0, [Array]::IndexOf($radioKeys, [string]$s.RadioQuality))
    $f.SetSubs.IsChecked = $s.Subtitles -eq 'True'; $f.SetEmbed.IsChecked = $s.SubsEmbed -eq 'True'
    $f.SetEmbed.IsEnabled = [bool]$f.SetSubs.IsChecked
    $f.SetSubs.Add_Click({ $f.SetEmbed.IsEnabled = [bool]$f.SetSubs.IsChecked })
    $f.SetAtOnce.SelectedIndex = [Math]::Max(0, [Math]::Min(2, [int]$s.AtOnce - 1))
    $f.SetUpd.IsChecked = $s.CheckUpdates -eq 'True'
    $showGip = { $f.SetGip.Text = if ($script:Gip) { "get_iplayer $($script:Gip.Version) in $($script:Gip.Folder)$(if ($script:Settings.LatestGip) { "  ·  newest: $($script:Settings.LatestGip)" })" } else { "get_iplayer isn't installed (or wasn't found)." } }
    & $showGip
    $pickFolder = { param($box)
        $d = New-Object HomeTools.FolderDialog
        $d.SelectedPath = $box.Text; $d.ShowNewFolderButton = $true
        if ($d.ShowDialog() -eq 'OK') { $box.Text = $d.SelectedPath } }
    $f.SetTvPick.Add_Click({ & $pickFolder $f.SetTv })
    $f.SetRadioPick.Add_Click({ & $pickFolder $f.SetRadio })
    $openFolder = { param($p) try { if (-not (Test-Path -LiteralPath $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }; Start-Process explorer.exe "`"$p`"" } catch { [void](Show-AppMessage "The folder couldn't be opened: $($_.Exception.Message)" -Owner $w) } }
    $f.SetTvOpen.Add_Click({ & $openFolder $f.SetTv.Text })
    $f.SetRadioOpen.Add_Click({ & $openFolder $f.SetRadio.Text })
    $f.SetGipPick.Add_Click({ Select-GipFolder; & $showGip })
    $f.SetGipFind.Add_Click({
        $script:Settings.GipFolder = ''; Save-AppSetting
        $script:Gip = Find-Gip; & $showGip; Show-GipBanner; Show-Summary
        if ($script:Gip -and -not $script:Lists['tv'].Count) { Start-Listing 'tv'; Start-Listing 'radio' } })
    $f.SetGipCheck.Add_Click({ $script:Settings.LastUpdateCheck = ''; Start-UpdateCheck -Now; $f.SetGip.Text = 'Checking...'
        $t = New-Object Windows.Threading.DispatcherTimer; $t.Interval = [TimeSpan]::FromMilliseconds(400)
        $t.Add_Tick({ try { if (-not $script:UpdateFetch) { $this.Stop(); & $showGip } } catch { $this.Stop() } }); $t.Start() })
    $f.SetGipWeb.Add_Click({ Open-Web $script:GipWebsite })
    $f.SetCancel.Add_Click({ $w.Close() })
    $f.SetSave.Add_Click({
        $tvDefault = Join-Path ([Environment]::GetFolderPath('MyVideos')) 'iPlayer'
        $raDefault = Join-Path ([Environment]::GetFolderPath('MyMusic')) 'BBC Sounds'
        $script:Settings.TvFolder = if ($f.SetTv.Text -eq $tvDefault) { '' } else { $f.SetTv.Text }
        $script:Settings.RadioFolder = if ($f.SetRadio.Text -eq $raDefault) { '' } else { $f.SetRadio.Text }
        $script:Settings.SubFolder = [string][bool]$f.SetSub.IsChecked
        $script:Settings.TvQuality = $tvKeys[[Math]::Max(0, $f.SetTvQ.SelectedIndex)]
        $script:Settings.RadioQuality = $radioKeys[[Math]::Max(0, $f.SetRadioQ.SelectedIndex)]
        $script:Settings.Subtitles = [string][bool]$f.SetSubs.IsChecked
        $script:Settings.SubsEmbed = [string][bool]($f.SetSubs.IsChecked -and $f.SetEmbed.IsChecked)
        $script:Settings.AtOnce = [string]($f.SetAtOnce.SelectedIndex + 1)
        $script:Settings.CheckUpdates = [string][bool]$f.SetUpd.IsChecked
        Save-AppSetting
        Set-Status 'Settings saved. They apply to downloads that haven''t started yet.' 'Good'
        Show-JobState; Start-NextJobs
        $w.Close() })
    [void]$w.ShowDialog()
}
#endregion SETTINGS

# ---------------------------------------------------------------------------
#  Main window
# ---------------------------------------------------------------------------
$mainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="1320" Height="840" MinWidth="1060" MinHeight="640" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI" FontSize="14" Background="{Page}" Foreground="{Ink}">
  <Window.Resources>
STYLES
  </Window.Resources>
  <DockPanel x:Name="Root">
    <Border DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,0,0,1" Padding="18,12">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnLink" Content="Get from a link..." ToolTip="Download from a BBC iPlayer or BBC Sounds web address: one episode or a whole series"/>
          <Button x:Name="BtnSettings" Content="Settings" Margin="0" ToolTip="Where downloads go, quality, subtitles and get_iplayer"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal">
          <Image x:Name="ImgLogo" Width="34" Height="34" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="iPlayer Downloader" FontSize="20" FontWeight="SemiBold"/>
            <TextBlock x:Name="TxtSummary" Foreground="{Soft}" FontSize="12"/>
          </StackPanel>
        </StackPanel>
      </DockPanel>
    </Border>
    <Border x:Name="GipBanner" DockPanel.Dock="Top" Background="{Card}" BorderBrush="{Warn}" BorderThickness="0,0,0,2" Padding="18,10" Visibility="Collapsed">
      <DockPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center" Margin="12,0,0,0">
          <Button x:Name="BtnGipInstall" Style="{StaticResource Accent}"/>
          <Button x:Name="BtnGipFolder" Content="I have it somewhere else..." ToolTip="Show the app the folder get_iplayer is in"/>
          <Button x:Name="BtnGipWeb" Content="What's get_iplayer?" Style="{StaticResource Small}" VerticalAlignment="Center"/>
          <Button x:Name="BtnGipLater" Content="Not now" Style="{StaticResource Small}" VerticalAlignment="Center" Margin="0"/>
        </StackPanel>
        <TextBlock Text="&#xE7BA;" FontFamily="Segoe MDL2 Assets" FontSize="18" Foreground="{Warn}" VerticalAlignment="Center" Margin="0,0,12,0"/>
        <TextBlock x:Name="TxtGipBanner" TextWrapping="Wrap" VerticalAlignment="Center"/>
      </DockPanel>
    </Border>
    <Border DockPanel.Dock="Bottom" Background="{Card}" BorderBrush="{Line}" BorderThickness="0,1,0,0" Padding="18,10">
      <DockPanel VerticalAlignment="Center">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnLook" Style="{StaticResource Small}"/>
          <Button x:Name="BtnHelp" Content="Help" ToolTip="Help (F1)" Style="{StaticResource Small}"/>
          <Button x:Name="BtnAbout" Content="About" Style="{StaticResource Small}" Margin="0"/>
        </StackPanel>
        <TextBlock x:Name="TxtStatus" VerticalAlignment="Center" TextWrapping="Wrap" Foreground="{Soft}" Margin="0,0,16,0"/>
      </DockPanel>
    </Border>
    <Grid Margin="16,14,16,14">
      <Grid.ColumnDefinitions><ColumnDefinition Width="1.45*" MinWidth="560"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*" MinWidth="400"/></Grid.ColumnDefinitions>

      <!-- Programmes -->
      <DockPanel>
        <ListBox x:Name="LstTabs" DockPanel.Dock="Top" BorderThickness="0" Background="Transparent" Margin="0,0,0,8" ScrollViewer.HorizontalScrollBarVisibility="Disabled"
                 ItemContainerStyle="{StaticResource Tabs}">
          <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
          <ListBox.ItemTemplate><DataTemplate>
            <StackPanel Orientation="Horizontal">
              <TextBlock Text="{Binding Name}"/>
              <TextBlock Text="{Binding Count}" FontSize="12" FontWeight="Normal" Foreground="{Ink}" Opacity="0.7" VerticalAlignment="Center" Margin="6,1,0,0"/>
            </StackPanel>
          </DataTemplate></ListBox.ItemTemplate>
        </ListBox>

        <DockPanel DockPanel.Dock="Top" Margin="0,0,0,8">
          <Button x:Name="BtnRefresh" DockPanel.Dock="Right" Content="Refresh" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" ToolTip="Get the list again from the BBC"/>
          <ComboBox x:Name="CmbSort" DockPanel.Dock="Right" Width="140" Margin="8,0,0,0" ToolTip="The order of the list">
            <ComboBoxItem Content="Newest first" Tag="Newest"/><ComboBoxItem Content="A to Z" Tag="Name"/><ComboBoxItem Content="Leaving soon" Tag="Leaving"/>
          </ComboBox>
          <ComboBox x:Name="CmbChannel" DockPanel.Dock="Right" Width="170" Margin="8,0,0,0" ToolTip="Only programmes from this channel"/>
          <Button x:Name="BtnClearFind" DockPanel.Dock="Right" Content="Clear" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Center" IsEnabled="False" ToolTip="Empty the find box"/>
          <Grid>
            <TextBox x:Name="TxtFind" Height="32" ToolTip="Show only programmes with all these words (name, episode, channel or description). Ctrl+F"/>
            <StackPanel x:Name="TxtFindHint" Orientation="Horizontal" Margin="11,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False">
              <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{Soft}" VerticalAlignment="Center" Margin="0,1,8,0"/>
              <TextBlock Text="Find a programme" Foreground="{Soft}" VerticalAlignment="Center"/>
            </StackPanel>
          </Grid>
        </DockPanel>

        <DockPanel x:Name="FollowBar" DockPanel.Dock="Top" Margin="0,0,0,4" Visibility="Collapsed">
          <Button x:Name="BtnUnfollow" DockPanel.Dock="Right" Content="Stop following" Style="{StaticResource Small}" Margin="8,0,0,0" VerticalAlignment="Top" ToolTip="Stop following the programme picked here"/>
          <ListBox x:Name="LstFollow" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled" ItemContainerStyle="{StaticResource Chips}" DisplayMemberPath="Name">
            <ListBox.ItemsPanel><ItemsPanelTemplate><WrapPanel/></ItemsPanelTemplate></ListBox.ItemsPanel>
          </ListBox>
        </DockPanel>

        <DockPanel DockPanel.Dock="Top" Margin="2,0,0,8">
          <TextBlock x:Name="TxtCount" DockPanel.Dock="Right" Foreground="{Soft}" FontSize="12" VerticalAlignment="Center" Margin="12,0,2,0"/>
          <CheckBox x:Name="ChkHideGot" DockPanel.Dock="Right" Content="Hide ones I've got" FontSize="12.5" Foreground="{Soft}" Margin="12,0,0,0"/>
          <TextBlock x:Name="TxtTabNote" Foreground="{Soft}" FontSize="12.5" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
        </DockPanel>

        <Border x:Name="WorkPanel" DockPanel.Dock="Top" Style="{StaticResource Card}" Padding="14,10" Margin="0,0,0,10" Visibility="Collapsed">
          <StackPanel VerticalAlignment="Center">
            <TextBlock x:Name="WorkLabel" FontWeight="SemiBold" TextWrapping="Wrap"/>
            <ProgressBar IsIndeterminate="True" Margin="0,8,0,0"/>
          </StackPanel>
        </Border>

        <DockPanel DockPanel.Dock="Bottom" Margin="0,10,0,0">
          <WrapPanel x:Name="ProgTools">
            <Button x:Name="BtnDownload" Style="{StaticResource Accent}" ToolTip="Add the picked programmes to Downloads (or double-click one, or press Enter)">
              <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE896;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Download"/></StackPanel>
            </Button>
            <Button x:Name="BtnDownloadAll" Content="Download all" ToolTip="Add every episode in this list that you haven't got to Downloads"/>
            <Button x:Name="BtnEpisodes" Content="All episodes" ToolTip="Find every episode of this programme that can be downloaded now, older ones too"/>
            <Button x:Name="BtnFollow">
              <StackPanel Orientation="Horizontal"><TextBlock x:Name="TxtFollowIcon" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock x:Name="TxtFollowWord"/></StackPanel>
            </Button>
            <Button x:Name="BtnWatch" Content="Open on the BBC" ToolTip="Open this programme's page on BBC iPlayer or BBC Sounds"/>
            <StackPanel x:Name="FollowTools" Orientation="Horizontal" Visibility="Collapsed">
              <Button x:Name="BtnGetNew" Content="Get new ones" ToolTip="Download every episode of the programmes you follow that you haven't got"/>
              <CheckBox x:Name="ChkAutoFollow" Content="Download new episodes when the app opens" FontSize="12.5" VerticalAlignment="Center"/>
            </StackPanel>
          </WrapPanel>
          <WrapPanel x:Name="DlTools" Visibility="Collapsed">
            <Button x:Name="BtnPlay" Style="{StaticResource Accent}" ToolTip="Open the picked download in its player">
              <StackPanel Orientation="Horizontal"><TextBlock Text="&#xE768;" FontFamily="Segoe MDL2 Assets" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Play"/></StackPanel>
            </Button>
            <Button x:Name="BtnShow" Content="Show in folder" ToolTip="Show the file in File Explorer"/>
            <Button x:Name="BtnAgain" Content="Download again" ToolTip="Get it again (for example in better quality, or if the file was deleted)"/>
          </WrapPanel>
        </DockPanel>

        <Border Style="{StaticResource Card}" Padding="6">
          <Grid>
            <TextBlock x:Name="TxtNoItems" Foreground="{Soft}" TextWrapping="Wrap" Margin="10,8" LineHeight="20"/>
            <ListBox x:Name="LstProgs" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled" SelectionMode="Extended"
                     VirtualizingPanel.IsVirtualizing="True" VirtualizingPanel.VirtualizationMode="Recycling" ScrollViewer.CanContentScroll="True">
              <ListBox.ItemTemplate><DataTemplate>
                <DockPanel ToolTip="{Binding Tip}">
                  <Grid DockPanel.Dock="Left" Width="112" Height="63" Margin="0,0,12,0" VerticalAlignment="Center">
                    <Border CornerRadius="5" Background="{Tile}">
                      <TextBlock Text="{Binding Initials}" Foreground="{TileInk}" FontWeight="SemiBold" FontSize="18" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                    </Border>
                    <Image Source="{Binding ThumbPath}" Stretch="UniformToFill" RenderOptions.BitmapScalingMode="HighQuality">
                      <Image.Clip><RectangleGeometry Rect="0,0,112,63" RadiusX="5" RadiusY="5"/></Image.Clip>
                    </Image>
                  </Grid>
                  <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Top" Margin="6,2,2,0">
                    <Border x:Name="BLeave" Style="{StaticResource Badge}" Background="{Warn}"><TextBlock Text="LEAVING SOON" FontSize="10" FontWeight="Bold" Foreground="{Card}"/></Border>
                    <Border x:Name="BQueue" Style="{StaticResource Badge}" Background="{Accent}"><TextBlock Text="IN QUEUE" FontSize="10" FontWeight="Bold" Foreground="{AccentInk}"/></Border>
                    <Border x:Name="BGot" Style="{StaticResource Badge}" Background="{Lime}"><TextBlock Text="GOT IT" FontSize="10" FontWeight="Bold" Foreground="{LimeInk}"/></Border>
                  </StackPanel>
                  <StackPanel VerticalAlignment="Center">
                    <TextBlock Text="{Binding Name}" FontWeight="SemiBold" FontSize="14.5" TextTrimming="CharacterEllipsis"/>
                    <TextBlock Text="{Binding Sub}" Foreground="{Soft}" FontSize="12.5" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/>
                    <TextBlock Text="{Binding When}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis" Margin="0,1,0,0"/>
                  </StackPanel>
                </DockPanel>
                <DataTemplate.Triggers>
                  <DataTrigger Binding="{Binding Got}" Value="True"><Setter TargetName="BGot" Property="Visibility" Value="Visible"/></DataTrigger>
                  <DataTrigger Binding="{Binding Queued}" Value="True"><Setter TargetName="BQueue" Property="Visibility" Value="Visible"/></DataTrigger>
                  <DataTrigger Binding="{Binding LeavingSoon}" Value="True"><Setter TargetName="BLeave" Property="Visibility" Value="Visible"/></DataTrigger>
                </DataTemplate.Triggers>
              </DataTemplate></ListBox.ItemTemplate>
            </ListBox>
          </Grid>
        </Border>
      </DockPanel>

      <!-- The picked programme and the downloads -->
      <Grid Grid.Column="2">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
        <Border Style="{StaticResource Card}" Padding="16,14">
          <Grid>
            <TextBlock x:Name="TxtNoDetails" Text="Pick a programme to see more about it." Foreground="{Soft}" Margin="2,4"/>
            <StackPanel x:Name="Details" Visibility="Collapsed">
              <Grid Width="360" Height="202" HorizontalAlignment="Left">
                <Border CornerRadius="6" Background="{Tile}">
                  <TextBlock Text="{Binding Initials}" Foreground="{TileInk}" FontWeight="SemiBold" FontSize="44" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <Image Source="{Binding BigPath}" Stretch="UniformToFill" RenderOptions.BitmapScalingMode="HighQuality">
                  <Image.Clip><RectangleGeometry Rect="0,0,360,202" RadiusX="6" RadiusY="6"/></Image.Clip>
                </Image>
                <Border CornerRadius="4" Background="#CC000000" Padding="7,2" Margin="8" HorizontalAlignment="Left" VerticalAlignment="Top">
                  <TextBlock Text="{Binding KindWord}" Foreground="#FFFFFF" FontSize="11" FontWeight="Bold"/>
                </Border>
              </Grid>
              <TextBlock Text="{Binding Name}" FontSize="18" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,12,0,0"/>
              <TextBlock Text="{Binding Sub}" Foreground="{Soft}" TextWrapping="Wrap" Margin="0,3,0,0"/>
              <TextBlock Text="{Binding When}" Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="0,2,0,0"/>
              <ScrollViewer MaxHeight="96" VerticalScrollBarVisibility="Auto" Margin="0,8,0,0">
                <TextBlock Text="{Binding Desc}" TextWrapping="Wrap" LineHeight="19" Margin="0,0,8,0"/>
              </ScrollViewer>
            </StackPanel>
          </Grid>
        </Border>

        <Border Grid.Row="1" Style="{StaticResource Card}" Padding="14,12" Margin="0,12,0,0">
          <DockPanel>
            <DockPanel DockPanel.Dock="Top">
              <TextBlock Text="Downloads" FontWeight="SemiBold" FontSize="15"/>
              <TextBlock x:Name="TxtJobsCount" Foreground="{Soft}" FontSize="12" VerticalAlignment="Center" Margin="10,1,0,0" TextTrimming="CharacterEllipsis"/>
            </DockPanel>
            <DockPanel DockPanel.Dock="Top" Margin="0,4,0,0">
              <Button x:Name="BtnQuality" DockPanel.Dock="Right" Content="Change" Style="{StaticResource Small}" Margin="8,0,0,0" FontSize="12" Padding="8,2" ToolTip="Quality, subtitles and where downloads go (Settings)"/>
              <TextBlock x:Name="TxtQuality" Foreground="{Soft}" FontSize="12" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
            </DockPanel>
            <WrapPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
              <Button x:Name="BtnStop" Content="Stop" Style="{StaticResource Small}" ToolTip="Stop the picked download (Delete)"/>
              <Button x:Name="BtnRetry" Content="Try again" Style="{StaticResource Small}"/>
              <Button x:Name="BtnWhat" Content="What happened" Style="{StaticResource Small}" ToolTip="What get_iplayer said about the picked download"/>
              <Button x:Name="BtnPlayJob" Content="Play" Style="{StaticResource Small}"/>
              <Button x:Name="BtnShowJob" Content="Show in folder" Style="{StaticResource Small}"/>
              <Button x:Name="BtnClearDone" Content="Clear finished" Style="{StaticResource Small}" Margin="0"/>
            </WrapPanel>
            <Grid Margin="0,8,0,0">
              <TextBlock x:Name="TxtNoJobs" Text="Programmes you download show here, with how far they've got." Foreground="{Soft}" FontSize="12.5" TextWrapping="Wrap" Margin="4,4"/>
              <ListBox x:Name="LstJobs" BorderThickness="0" Background="Transparent" ScrollViewer.HorizontalScrollBarVisibility="Disabled" SelectionMode="Extended">
                <ListBox.ItemTemplate><DataTemplate>
                  <DockPanel ToolTip="{Binding Item.Tip}">
                    <Grid DockPanel.Dock="Left" Width="64" Height="36" Margin="0,2,10,0" VerticalAlignment="Top">
                      <Border CornerRadius="4" Background="{Tile}">
                        <TextBlock Text="{Binding Item.Initials}" Foreground="{TileInk}" FontWeight="SemiBold" FontSize="12" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                      </Border>
                      <Image Source="{Binding Item.ThumbPath}" Stretch="UniformToFill">
                        <Image.Clip><RectangleGeometry Rect="0,0,64,36" RadiusX="4" RadiusY="4"/></Image.Clip>
                      </Image>
                    </Grid>
                    <StackPanel>
                      <TextBlock Text="{Binding Name}" FontWeight="SemiBold" FontSize="13.5" TextTrimming="CharacterEllipsis"/>
                      <TextBlock x:Name="Ep" Text="{Binding Episode}" Foreground="{Soft}" FontSize="12" TextTrimming="CharacterEllipsis"/>
                      <TextBlock x:Name="Det" Text="{Binding Detail}" Foreground="{Soft}" FontSize="12" TextWrapping="Wrap" Margin="0,2,0,0"/>
                      <ProgressBar x:Name="Bar" Value="{Binding Percent, Mode=OneWay}" Maximum="100" Margin="0,5,0,2"/>
                    </StackPanel>
                  </DockPanel>
                  <DataTemplate.Triggers>
                    <DataTrigger Binding="{Binding IsDone}" Value="True"><Setter TargetName="Det" Property="Foreground" Value="{Good}"/><Setter TargetName="Bar" Property="Visibility" Value="Collapsed"/></DataTrigger>
                    <DataTrigger Binding="{Binding IsBad}" Value="True"><Setter TargetName="Det" Property="Foreground" Value="{Bad}"/><Setter TargetName="Bar" Property="Visibility" Value="Collapsed"/></DataTrigger>
                    <DataTrigger Binding="{Binding State}" Value="Stopped"><Setter TargetName="Bar" Property="Visibility" Value="Collapsed"/></DataTrigger>
                    <DataTrigger Binding="{Binding State}" Value="Waiting"><Setter TargetName="Bar" Property="Opacity" Value="0.35"/></DataTrigger>
                    <DataTrigger Binding="{Binding Episode}" Value=""><Setter TargetName="Ep" Property="Visibility" Value="Collapsed"/></DataTrigger>
                  </DataTemplate.Triggers>
                </DataTemplate></ListBox.ItemTemplate>
              </ListBox>
            </Grid>
          </DockPanel>
        </Border>
      </Grid>
    </Grid>
  </DockPanel>
</Window>
'@.Replace('STYLES', $script:Styles)

function Set-Status([string]$Text, [string]$Tone = 'Soft') {
    $ui = $script:UI
    if (-not $ui) { return }
    $ui.TxtStatus.Text = $Text
    $ui.TxtStatus.Foreground = Get-Brush $Tone
}

function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        Write-AppLog "Error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)"
        [void](Show-AppMessage "Something went wrong:`n`n$($_.Exception.Message)")
    }
}

# ---------------------------------------------------------------------------
#  Start
# ---------------------------------------------------------------------------
try {
    $window = New-XamlWindow $mainXaml
    $script:Window = $window
    $window.Title = "$script:AppName v$script:AppVersion"
    $area = [Windows.SystemParameters]::WorkArea
    $window.Width  = [Math]::Min($area.Width, [Math]::Max(1320, $area.Width * 0.74))
    $window.Height = [Math]::Min($area.Height, [Math]::Max(840, $area.Height * 0.84))
    $saved = @("$($script:Settings.Window)" -split ',' | Where-Object { $_ -ne '' })
    if ($saved.Count -ge 4) {
        $l = [double]$saved[0]; $tp = [double]$saved[1]; $wd = [double]$saved[2]; $ht = [double]$saved[3]
        $vs = [Windows.SystemParameters]::VirtualScreenWidth; $vh = [Windows.SystemParameters]::VirtualScreenHeight
        $vl = [Windows.SystemParameters]::VirtualScreenLeft; $vt = [Windows.SystemParameters]::VirtualScreenTop
        if ($wd -ge 900 -and $ht -ge 500 -and $l -ge $vl - 50 -and $tp -ge $vt - 50 -and $l + 200 -le $vl + $vs -and $tp + 100 -le $vt + $vh) {
            $window.WindowStartupLocation = 'Manual'; $window.Left = $l; $window.Top = $tp; $window.Width = $wd; $window.Height = $ht
            if ($saved.Count -ge 5 -and $saved[4] -eq '1') { $window.WindowState = 'Maximized' }
        }
    }
    $zoom = [Math]::Max(1.0, [Math]::Min(1.3, $area.Width / 1900.0))
    if ($zoom -gt 1.01) { $window.FindName('Root').LayoutTransform = New-Object Windows.Media.ScaleTransform $zoom, $zoom }
    $icon = Get-AppIcon
    if ($icon) { $window.Icon = $icon }
    $ui = @{}
    foreach ($n in 'ImgLogo', 'TxtSummary', 'BtnLink', 'BtnSettings', 'GipBanner', 'TxtGipBanner', 'BtnGipInstall', 'BtnGipFolder', 'BtnGipWeb', 'BtnGipLater',
                   'BtnLook', 'BtnHelp', 'BtnAbout', 'TxtStatus', 'LstTabs', 'BtnRefresh', 'CmbSort', 'CmbChannel', 'BtnClearFind', 'TxtFind', 'TxtFindHint',
                   'FollowBar', 'BtnUnfollow', 'LstFollow', 'TxtCount', 'ChkHideGot', 'TxtTabNote', 'WorkPanel', 'WorkLabel',
                   'ProgTools', 'BtnDownload', 'BtnDownloadAll', 'BtnEpisodes', 'BtnFollow', 'TxtFollowIcon', 'TxtFollowWord', 'BtnWatch', 'FollowTools', 'BtnGetNew', 'ChkAutoFollow',
                   'DlTools', 'BtnPlay', 'BtnShow', 'BtnAgain', 'TxtNoItems', 'LstProgs', 'TxtNoDetails', 'Details',
                   'TxtJobsCount', 'BtnQuality', 'TxtQuality', 'BtnStop', 'BtnRetry', 'BtnWhat', 'BtnPlayJob', 'BtnShowJob', 'BtnClearDone', 'TxtNoJobs', 'LstJobs') { $ui[$n] = $window.FindName($n) }
    $script:UI = $ui
    $ui.ImgLogo.Source = Get-AssetImage 'iPlayer-Downloader.png'

    $script:Timer = New-Object Windows.Threading.DispatcherTimer
    $script:Timer.Interval = [TimeSpan]::FromMilliseconds(250)
    $script:Timer.Add_Tick({ try { Update-Work } catch { Write-AppLog "Tick: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" } })

    $setLook = { $ui.BtnLook.Content = switch ($script:Settings.Look) { 'Dark' { 'Look: Dark' } 'System' { 'Look: Auto' } default { 'Look: Light' } } }
    & $setLook
    $ui.BtnLook.ToolTip = 'Light, dark, or the same as Windows. Used the next time the app starts.'
    $ui.BtnLook.Add_Click({
        $script:Settings.Look = switch ($script:Settings.Look) { 'Light' { 'Dark' } 'Dark' { 'System' } default { 'Light' } }
        Save-AppSetting; & $setLook
        Set-Status 'Look saved. It is used the next time the app starts.'
    })
    $ui.BtnHelp.Add_Click({ Show-Help })
    $window.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'F1') { $e.Handled = $true; Show-Help } })
    $ui.BtnAbout.Add_Click({ Show-About -Owner $window })
    $ui.BtnSettings.Add_Click({ Invoke-Safely { Show-Settings } })
    $ui.BtnQuality.Add_Click({ Invoke-Safely { Show-Settings } })
    $ui.BtnLink.Add_Click({ Invoke-Safely { Start-Link } })

    # get_iplayer banner
    $ui.BtnGipInstall.Add_Click({ Invoke-Safely { Start-GipInstall } })
    $ui.BtnGipFolder.Add_Click({ Invoke-Safely { Select-GipFolder } })
    $ui.BtnGipWeb.Add_Click({ Open-Web $script:GipWebsite })
    $ui.BtnGipLater.Add_Click({ $script:BannerLater = $true; Show-GipBanner })

    # The list
    $ui.LstTabs.Add_SelectionChanged({
        if ($script:TabsLoading -or -not $ui.LstTabs.SelectedItem) { return }
        $script:Tab = $ui.LstTabs.SelectedItem.Key
        Invoke-Safely {
            if ($script:Tab -eq 'Following') { Show-FollowChips }
            $ui.FollowTools.Visibility = if ($script:Tab -eq 'Following') { 'Visible' } else { 'Collapsed' }
            $ui.ChkHideGot.Visibility = if ($script:Tab -eq 'Downloaded') { 'Collapsed' } else { 'Visible' }
            Set-Channels
            Show-List
        }
    })
    $ui.LstFollow.Add_SelectionChanged({ if (-not $script:ChipsLoading -and $script:Tab -eq 'Following') { Invoke-Safely { Set-Channels; Show-List } } })
    $ui.CmbChannel.Add_SelectionChanged({ if (-not $script:ChannelsLoading) { Invoke-Safely { Show-List } } })
    $sortPick = $ui.CmbSort.Items | Where-Object { $_.Tag -eq $script:Settings.Sort } | Select-Object -First 1
    $ui.CmbSort.SelectedItem = if ($sortPick) { $sortPick } else { $ui.CmbSort.Items[0] }
    $ui.CmbSort.Add_SelectionChanged({ if ($ui.CmbSort.SelectedItem) { $script:Settings.Sort = [string]$ui.CmbSort.SelectedItem.Tag; Invoke-Safely { Show-List } } })
    $ui.ChkHideGot.IsChecked = $script:Settings.HideGot -eq 'True'
    $ui.ChkHideGot.Add_Click({ $script:Settings.HideGot = [string][bool]$ui.ChkHideGot.IsChecked; Invoke-Safely { Show-List } })
    $ui.BtnClearFind.Add_Click({ $ui.TxtFind.Text = ''; [void]$ui.TxtFind.Focus() })
    $script:FindTimer = New-Object Windows.Threading.DispatcherTimer
    $script:FindTimer.Interval = [TimeSpan]::FromMilliseconds(180)
    $script:FindTimer.Add_Tick({ $script:FindTimer.Stop(); Invoke-Safely { Show-List } })
    $ui.TxtFind.Add_TextChanged({
        $ui.BtnClearFind.IsEnabled = [bool]$ui.TxtFind.Text
        $ui.TxtFindHint.Visibility = if ($ui.TxtFind.Text) { 'Collapsed' } else { 'Visible' }
        $script:FindTimer.Stop(); $script:FindTimer.Start()
    })
    $ui.BtnRefresh.Add_Click({ Invoke-Safely {
        switch ($script:Tab) {
            'TV' { Start-Listing 'tv' -Fresh }
            'Radio' { Start-Listing 'radio' -Fresh }
            'Downloaded' { Read-History; Update-Marks; Update-Tabs; Show-List; Set-Status 'Downloaded list read again.' }
            default { Start-Listing 'tv' -Fresh; Start-Listing 'radio' -Fresh }
        }
        Show-List
    } })
    $ui.LstProgs.Add_SelectionChanged({ Show-Buttons })
    $ui.LstProgs.Add_MouseDoubleClick({ param($s, $e)
        if (-not ($e.OriginalSource -is [Windows.Media.Visual]) -or -not $ui.LstProgs.SelectedItem) { return }
        Invoke-Safely { if ($script:Tab -eq 'Downloaded') { Open-ProgFile } else { Add-Download @($ui.LstProgs.SelectedItem) } } })
    $ui.LstProgs.Add_KeyDown({ param($s, $e)
        if ($e.Key -eq 'Return' -and $ui.LstProgs.SelectedItem) {
            Invoke-Safely { if ($script:Tab -eq 'Downloaded') { Open-ProgFile } else { Add-Download (Get-Picked) } }
            $e.Handled = $true
        } })
    $ui.BtnDownload.Add_Click({ Invoke-Safely { Add-Download (Get-Picked) } })
    $ui.BtnDownloadAll.Add_Click({ Invoke-Safely { Add-Download @($ui.LstProgs.ItemsSource | Where-Object { -not $_.Got -and -not $_.Queued }) } })
    $ui.BtnEpisodes.Add_Click({ Invoke-Safely { Start-Episodes } })
    $ui.BtnFollow.Add_Click({ Invoke-Safely { Switch-Follow } })
    $ui.BtnWatch.Add_Click({ $p = Get-Picked | Select-Object -First 1; if ($p) { Open-Web $p.WebUrl } })
    $ui.BtnGetNew.Add_Click({ Invoke-Safely { Get-NewFollowed } })
    $ui.ChkAutoFollow.IsChecked = $script:Settings.AutoFollow -eq 'True'
    $ui.ChkAutoFollow.Add_Click({ $script:Settings.AutoFollow = [string][bool]$ui.ChkAutoFollow.IsChecked; Save-AppSetting })
    $ui.BtnUnfollow.Add_Click({ Invoke-Safely { Remove-Follow } })
    $ui.BtnPlay.Add_Click({ Invoke-Safely { Open-ProgFile } })
    $ui.BtnShow.Add_Click({ Invoke-Safely { Open-ProgFile -Folder } })
    $ui.BtnAgain.Add_Click({ Invoke-Safely { Add-Download (Get-Picked) -Again } })

    # Downloads
    $ui.LstJobs.ItemsSource = $script:Jobs
    $ui.LstJobs.Add_SelectionChanged({ Show-JobState })
    $ui.LstJobs.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Delete') { Invoke-Safely { Stop-Jobs -AndRemove }; $e.Handled = $true } })
    $ui.LstJobs.Add_MouseDoubleClick({ $j = $ui.LstJobs.SelectedItem; if ($j) { Invoke-Safely { if ($j.State -eq 'Done') { Open-JobFile } elseif ($j.Finished) { Show-JobLog } } } })
    $ui.BtnStop.Add_Click({ Invoke-Safely { Stop-Jobs } })
    $ui.BtnRetry.Add_Click({ Invoke-Safely { Restart-Jobs } })
    $ui.BtnWhat.Add_Click({ Invoke-Safely { Show-JobLog } })
    $ui.BtnPlayJob.Add_Click({ Invoke-Safely { Open-JobFile } })
    $ui.BtnShowJob.Add_Click({ Invoke-Safely { Open-JobFile -Folder } })
    $ui.BtnClearDone.Add_Click({ Invoke-Safely { Clear-Finished } })
    $script:Jobs.Add_CollectionChanged({ Show-JobState })

    # Keys: Ctrl+F find
    $window.Add_PreviewKeyDown({ param($s, $e)
        if ($e.Key -eq 'F' -and [Windows.Input.Keyboard]::Modifiers -eq 'Control') { [void]$ui.TxtFind.Focus(); $ui.TxtFind.SelectAll(); $e.Handled = $true }
    })

    $window.Add_ContentRendered({ Invoke-Safely {
        [IpCore.Thumbs]::Dir = $script:ThumbDir
        [IpCore.Web]::UserAgent = "iPlayer-Downloader/$script:AppVersion"
        [IpCore.Thumbs]::Prune(60)
        $script:Gip = if ($script:FakeDir -and $null -eq $env:IPLAYER_DOWNLOADER_GIP) { $null } else { Find-Gip }
        Read-Follows
        Read-History
        Read-Queue
        $script:Tab = if ($script:Settings.Tab -in 'TV', 'Radio', 'Following', 'Downloaded') { $script:Settings.Tab } else { 'TV' }
        $ui.FollowTools.Visibility = if ($script:Tab -eq 'Following') { 'Visible' } else { 'Collapsed' }
        $ui.ChkHideGot.Visibility = if ($script:Tab -eq 'Downloaded') { 'Collapsed' } else { 'Visible' }
        Update-Marks
        Update-Tabs
        if ($script:Tab -eq 'Following') { Show-FollowChips }
        Set-Channels
        Show-List
        Show-Summary
        Show-GipBanner
        Show-JobState
        $script:Timer.Start()
        if ($script:Gip -or $script:FakeDir) {
            Start-Listing 'tv'
            Start-Listing 'radio'
            Start-NextJobs
            Start-UpdateCheck
            if (-not $script:Hist.Count -and -not $script:Jobs.Count) { Set-Status 'Welcome! Pick a programme and press Download (or double-click it). Downloads show on the right.' }
        } else {
            Set-Status "get_iplayer isn't installed: use Install get_iplayer at the top." 'Warn'
        }
    } })
    $window.Add_Closing({ param($s, $e)
        $busy = @($script:Jobs | Where-Object { $_.Runner -and -not $_.Runner.Done })
        if ($busy.Count) {
            $go = Show-AppMessage ("{0} still downloading. Stop and close? It starts again from the beginning the next time the app opens." -f $(if ($busy.Count -eq 1) { "$($busy[0].Name) is" } else { "$($busy.Count) programmes are" })) -YesText 'Stop and close' -NoText 'Keep downloading'
            if (-not $go) { $e.Cancel = $true; return }
        }
        $script:Timer.Stop()
        Save-Queue
        foreach ($j in $busy) { $j.Runner.Kill() }
        foreach ($j in $busy) { Remove-Partial $j }
        foreach ($r in @($script:ListRun.Values)) { if ($r) { $r.Kill() } }
        if ($script:EpJob -and $script:EpJob.Runner) { $script:EpJob.Runner.Kill() }
        $script:Settings.Tab = if ($script:Tab -eq 'Episodes') { 'TV' } else { $script:Tab }
        $b = $window.RestoreBounds
        if ($b.Width -gt 0 -and $b.Height -gt 0) {
            $script:Settings.Window = '{0},{1},{2},{3},{4}' -f [int]$b.Left, [int]$b.Top, [int]$b.Width, [int]$b.Height, $(if ($window.WindowState -eq 'Maximized') { 1 } else { 0 })
        }
        Save-AppSetting
    })
    Write-AppLog "Started v$script:AppVersion from $script:ProgramDir"
    [void]$window.ShowDialog()
} catch {
    $inner = $_.Exception.InnerException
    $where = if ($inner -and $inner.ErrorRecord) { $inner.ErrorRecord.InvocationInfo.PositionMessage + ' ' + $inner.ErrorRecord.ScriptStackTrace } else { $_.InvocationInfo.PositionMessage }
    Write-AppLog "Error: $($_.Exception.Message) $where"
    [void][Windows.MessageBox]::Show("$script:AppName couldn't start:`n`n$($_.Exception.Message)`n`nDetails are in $script:LogPath", $script:AppName, 'OK', 'Error')
    exit 1
}
