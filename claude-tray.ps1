# Claude dans la zone de notification : % de la limite 5 h sur l'icône (ou de la limite la plus entamée s'il n'y en a pas),
# clic gauche = panneau (quotas généraux, quotas par modèle, tâches en cours).
# Thèmes : bouton palette du panneau (liste de choix), ou clic droit sur l'icône ; le choix est gardé dans claude-tray.theme.
# Lancer avec PowerShell 7 (pwsh -STA). -Check fichier.png : planche de tous les thèmes avec des quotas d'exemple, sans réseau ni icône.
param([string]$Check)

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing
Add-Type -Namespace Win -Name Api -MemberDefinition '[DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr h);'

$claude = Join-Path $env:USERPROFILE '.claude'
$usageEvery = 300   # secondes entre deux appels réseau. À 120 s le serveur répondait souvent 429 (journal du 26/11/2026) ; à ajuster d'après le journal.
$script:usage = $null; $script:usageErr = $null; $script:usageAt = $null; $script:plan = ''; $script:nextFetch = [datetime]::MinValue; $script:renewedFor = $null
$script:wait429 = 0; $script:tokenExp = $null; $script:tickErr = ''

# Journal : une ligne par événement (démarrage, chaque appel des quotas et son résultat, état du jeton, renouvellements).
# C'est la première chose à lire quand quelque chose cloche. Le jeton lui-même n'y est jamais écrit.
$logFile = Join-Path $PSScriptRoot 'claude-tray.log'
function Write-Log($msg) {
    try {
        if ((Get-Item $logFile -ErrorAction Ignore).Length -gt 1MB) { Set-Content $logFile (Get-Content $logFile -Tail 3000) }   # garde les derniers jours
        Add-Content $logFile "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg"
    } catch {}   # un journal inaccessible ne doit pas arrêter l'icône
}

# Attente après un 429 : au moins 5 min, doublée à chaque 429 consécutif jusqu'à 30 min, ou plus si le serveur le demande (Retry-After).
function Get-Wait429($prev, $retryAfter) { [math]::Max([int]$retryAfter, [math]::Min(1800, [math]::Max(2 * $prev, 300))) }

# --- Thèmes -------------------------------------------------------------------------------------------------------------
# Chaque thème ne liste que ce qui le distingue de $cyber (et de $soft). La fin du nom donne le type : …C couleur, …Radius arrondi,
# …Pad épaisseurs, …Font police, …Weight graisse ; un nombre reste un nombre ; tout le reste est un pinceau.
# Pinceaux : « #A » uni, « #A>#B » dégradé horizontal, préfixe v: vertical, d: diagonal, r: halo depuis le coin, b: tache centrée.
$cyber = @{
    Hud = $true; Aura = $false; Backdrop = $false   # Hud : libellés en capitales entre crochets ; Aura : taches qui dérivent ; Backdrop : fond = écran flouté
    Page = '#000000'; Halo = 'r:#737F1D1D>#007F1D1D'; TopLine = '#00EF4444>#EF4444>#00EF4444'; Edge = '#1AFFFFFF'; Rim = '#00000000'; SpotC = '#2EEF4444'
    ShadowC = '#EF4444'; ShadowBlur = 25; ShadowDepth = 0; ShadowOpacity = .4
    Blob1 = '#00000000'; Blob2 = '#00000000'; Blob3 = '#00000000'
    Fg = '#FAFAFA'; Nav = '#D4D4D4'; Body = '#A3A3A3'; Subtle = '#737373'; Title = '#F87171'
    AccentBright = '#EF4444'; Warning = '#F59E0B'; Busy = '#EF4444'
    BadgeFg = '#F87171'; BadgeLine = '#4DEF4444'; BadgeFill = '#407F1D1D'
    Card = '#00000000'; CardLine = '#00000000'; CardLinePad = '0'; CardRadius = 0; QuotaPad = '0'; TaskPad = '0'; GapPad = '0'; Divider = '#0DFFFFFF'
    Field = '#262626'; BarFg = '#DC2626>#EF4444'; BarWarning = '#DC2626>#EF4444'; BarAccentBright = '#DC2626>#EF4444'; BarGloss = '#00000000'
    BarHeight = 4; BarRadius = 2; BarGlow = .6
    Button = '#66000000'; ButtonLine = '#1AFFFFFF'; ButtonLinePad = '1'; HoverLine = '#4DEF4444'; HoverC = '#EF4444'; Chip = '#66000000'; ChipLine = '#1AFFFFFF'
    PanelRadius = 12; BadgeRadius = 10; ButtonRadius = 8; ChipRadius = 8
    SansFont = 'Inter, Segoe UI'; LabelFont = 'Cascadia Mono, Consolas'; NumFont = 'Inter, Segoe UI'
    TitleSize = 11; LabelSize = 11; SmallSize = 10; ButtonSize = 11; NumSize = 24; TitleWeight = 'Normal'; LabelWeight = 'Normal'; NumWeight = 'Bold'
}
# Socle des autres thèmes : cartes, casse normale, polices de Windows 11.
$soft = @{
    Hud = $false; TopLine = '#00000000'; QuotaPad = '16,12,16,0'; TaskPad = '16,2,16,2'; GapPad = '0,0,0,14'; CardLinePad = '1'
    CardRadius = 18; PanelRadius = 26; ButtonRadius = 15; ChipRadius = 10; BarHeight = 10; BarRadius = 5; BarGlow = .35
    SansFont = 'Segoe UI Variable Display, Segoe UI'; LabelFont = 'Segoe UI Variable Text, Segoe UI'; NumFont = 'Segoe UI Variable Display, Segoe UI'
    TitleSize = 19; LabelSize = 12.5; SmallSize = 11; ButtonSize = 12; TitleWeight = 'SemiBold'; LabelWeight = 'Medium'; NumWeight = 'SemiBold'
}
$themes = [ordered]@{
    'Cyber-néon' = @{}
    # Verre : le fond est l'écran situé derrière le panneau, flouté ; clair ou sombre ($glassNight) selon ce qu'il y a derrière.
    'Verre' = @{
        Backdrop = $true; Aura = $true
        Page = '#F2F2F7'; Halo = 'd:#B3FFFFFF>#73FFFFFF>#8CFFFFFF'; Edge = 'd:#FFFFFFFF>#59FFFFFF>#D9FFFFFF'; Rim = 'd:#B3FFFFFF>#00FFFFFF>#00FFFFFF>#66FFFFFF'; SpotC = '#80FFFFFF'
        ShadowC = '#000000'; ShadowBlur = 24; ShadowDepth = 5; ShadowOpacity = .32
        Blob1 = 'b:#59FFFFFF'; Blob2 = 'b:#335AC8FA'; Blob3 = 'b:#33FF9FB2'
        Fg = '#1D1D1F'; Nav = '#1D1D1F'; Body = '#3A3A3F'; Subtle = '#515157'; Title = '#1D1D1F'
        AccentBright = '#C4000F'; Warning = '#9A3B00'; Busy = '#0058C8'
        BadgeFg = '#1D1D1F'; BadgeLine = '#99FFFFFF'; BadgeFill = '#66FFFFFF'
        Card = '#59FFFFFF'; CardLine = 'v:#B3FFFFFF>#33FFFFFF'; Divider = '#1F000000'
        Field = '#24000000'; BarFg = '#0A7AFF>#4CC2FF'; BarWarning = '#FF8A00>#FFC130'; BarAccentBright = '#FF2D3F>#FF6F91'; BarGloss = 'v:#8CFFFFFF>#1AFFFFFF>#00FFFFFF'
        Button = 'v:#A6FFFFFF>#59FFFFFF'; ButtonLine = 'v:#FFFFFFFF>#4DFFFFFF'; HoverLine = '#FFFFFFFF'; HoverC = '#FFFFFF'; Chip = '#73FFFFFF'; ChipLine = '#80FFFFFF'
    }
    'Aurore' = @{
        Aura = $true
        Page = '#06141B'; Halo = 'v:#0006141B>#6606141B'; Edge = 'd:#4D9FFFE0>#14FFFFFF>#33B8E986'; SpotC = '#2E7DF5D0'
        ShadowC = '#0B8F7A'; ShadowBlur = 25; ShadowDepth = 0; ShadowOpacity = .45
        Blob1 = 'b:#D916B89A'; Blob2 = 'b:#D92563EB'; Blob3 = 'b:#A6A3D93B'
        Fg = '#F0FBF8'; Nav = '#E0F2EE'; Body = '#B9D3CE'; Subtle = '#94B0AB'; Title = '#F0FBF8'
        AccentBright = '#FF8078'; Warning = '#FFC76B'; Busy = '#6FF2CB'
        BadgeFg = '#C9FBEA'; BadgeLine = '#4D6FF2CB'; BadgeFill = '#2E16B89A'
        Card = '#5906141B'; CardLine = '#1FFFFFFF'; Divider = '#14FFFFFF'
        Field = '#26FFFFFF'; BarFg = '#16B89A>#C4F25B'; BarWarning = '#F2994A>#FFD76B'; BarAccentBright = '#F2416B>#FF9A6B'; BarHeight = 8; BarRadius = 4; BarGlow = .7
        Button = '#1FFFFFFF'; ButtonLine = '#26FFFFFF'; HoverLine = '#996FF2CB'; HoverC = '#6FF2CB'; Chip = '#1AFFFFFF'; ChipLine = '#1FFFFFFF'
    }
    'Bonbon' = @{
        Page = 'd:#FFE3EE>#FFF1E4>#E3EDFF'; Halo = 'v:#99FFFFFF>#00FFFFFF>#00FFFFFF'; Edge = '#FFFFFF'; SpotC = '#99FFFFFF'
        ShadowC = '#8A3B78'; ShadowBlur = 24; ShadowDepth = 5; ShadowOpacity = .35
        Fg = '#4B1D4A'; Nav = '#FFFFFF'; Body = '#6B4169'; Subtle = '#7D5679'; Title = '#4B1D4A'
        AccentBright = '#C8104F'; Warning = '#A34700'; Busy = '#7A2FD0'
        BadgeFg = '#FFFFFF'; BadgeLine = '#00000000'; BadgeFill = '#7A2FD0'
        Card = '#D9FFFFFF'; CardLine = '#FFFFFF'; CardRadius = 22; Divider = '#1F8A3B78'; PanelRadius = 30
        Field = '#F3DCE9'; BarFg = '#7A4DFF>#C86BFF'; BarWarning = '#FF8A1F>#FFC02E'; BarAccentBright = '#FF2E74>#FF7A59'; BarGloss = 'v:#B3FFFFFF>#26FFFFFF>#00FFFFFF>#1F000000'
        BarHeight = 16; BarRadius = 8; BarGlow = .45; NumSize = 27; NumWeight = 'Bold'; TitleWeight = 'Bold'; LabelWeight = 'SemiBold'
        Button = '#D6246E'; ButtonLine = '#99114A'; ButtonLinePad = '0,0,0,3'; HoverLine = '#99114A'; HoverC = '#FF2E74'; Chip = '#FBEAF3'; ChipLine = '#00000000'
    }
    'Suisse' = @{
        Page = '#FFFFFF'; Halo = '#00000000'; Edge = '#111111'; SpotC = '#0F000000'
        ShadowC = '#000000'; ShadowBlur = 18; ShadowDepth = 3; ShadowOpacity = .3
        Fg = '#111111'; Nav = '#111111'; Body = '#333333'; Subtle = '#666666'; Title = '#111111'
        AccentBright = '#D93A00'; Warning = '#111111'; Busy = '#D93A00'
        BadgeFg = '#FFFFFF'; BadgeLine = '#111111'; BadgeFill = '#111111'
        CardLinePad = '0'; QuotaPad = '0'; TaskPad = '0'; GapPad = '0'; Divider = '#111111'
        Field = '#E2E2E2'; BarFg = '#111111'; BarWarning = '#111111'; BarAccentBright = '#FF4A00'; BarGlow = 0; BarHeight = 6
        BarRadius = 0; CardRadius = 0; PanelRadius = 0; ButtonRadius = 0; ChipRadius = 0; BadgeRadius = 0
        Button = '#FFFFFF'; ButtonLine = '#111111'; HoverLine = '#FF4A00'; HoverC = '#FF4A00'; Chip = '#FFFFFF'; ChipLine = '#111111'
        SansFont = 'Bahnschrift, Segoe UI'; LabelFont = 'Bahnschrift, Segoe UI'; NumFont = 'Bahnschrift, Segoe UI'; NumSize = 36; NumWeight = 'Light'; TitleSize = 22
    }
}
# Logo de chaque thème : disque, anneau vide, jauge, puis losange < 50 %, dès 50 %, dès 80 %, inconnu.
$logos = @{
    'Cyber-néon' = '#000000 #262626 #EF4444 #FAFAFA #F59E0B #EF4444 #737373'
    'Verre'      = '#F7F9FC #CFD6E0 #0A7AFF #1D1D1F #FF8A00 #FF2D3F #9A9AA2'
    'Aurore'     = '#06141B #24444A #2FDDAE #C4F25B #FFC76B #FF6B6B #7C9893'
    'Bonbon'     = '#FFE3EE #F0BBD6 #8B4DFF #4B1D4A #FF8A1F #FF1F5A #B58CAE'
    'Suisse'     = '#FFFFFF #CFCFCF #111111 #111111 #111111 #FF4A00 #8A8A8A'
}
# Verre posé sur un fond sombre : s'ajoute à « Verre ».
$glassNight = @{
    Page = '#1C1C1E'; Halo = 'd:#8C2C2C32>#731C1C1E>#8C26262B'; Edge = 'd:#B3FFFFFF>#26FFFFFF>#73FFFFFF'; Rim = 'd:#40FFFFFF>#00FFFFFF>#00FFFFFF>#26FFFFFF'; SpotC = '#33FFFFFF'; ShadowOpacity = .5
    Blob1 = 'b:#26FFFFFF'; Blob2 = 'b:#330A84FF'; Blob3 = 'b:#26FF6F91'
    Fg = '#FFFFFF'; Nav = '#FFFFFF'; Body = '#E3E3E8'; Subtle = '#C2C2C9'; Title = '#FFFFFF'; AccentBright = '#FF9A94'; Warning = '#FFC15A'; Busy = '#7CC4FF'
    BadgeFg = '#FFFFFF'; BadgeLine = '#40FFFFFF'; BadgeFill = '#26FFFFFF'; Card = '#1AFFFFFF'; CardLine = 'v:#40FFFFFF>#0DFFFFFF'; Divider = '#1FFFFFFF'
    Field = '#33FFFFFF'; Button = 'v:#40FFFFFF>#1AFFFFFF'; ButtonLine = 'v:#66FFFFFF>#1AFFFFFF'; HoverLine = '#B3FFFFFF'; Chip = '#1FFFFFFF'; ChipLine = '#26FFFFFF'
}

function ConvertTo-Brush([string]$v) {
    $kind, $list = if ($v -match '^([vdrb]):(.+)$') { $Matches[1], $Matches[2] } else { 'h', $v }
    $c = @($list -split '>' | ForEach-Object { [System.Windows.Media.ColorConverter]::ConvertFromString($_) })
    if ($kind -eq 'b') { $c += [System.Windows.Media.Color]::FromArgb(0, $c[0].R, $c[0].G, $c[0].B) }
    if ($c.Count -eq 1) { $b = [System.Windows.Media.SolidColorBrush]::new($c[0]) }
    else {
        $stops = [System.Windows.Media.GradientStopCollection]::new()
        for ($i = 0; $i -lt $c.Count; $i++) { $stops.Add([System.Windows.Media.GradientStop]::new($c[$i], $i / ($c.Count - 1))) }
        $b = if ($kind -in 'r', 'b') { [System.Windows.Media.RadialGradientBrush]::new($stops) }
        else { [System.Windows.Media.LinearGradientBrush]::new($stops, [System.Windows.Point]::new(0, 0), [System.Windows.Point]::new([int]($kind -ne 'v'), [int]($kind -ne 'h'))) }
        if ($kind -eq 'r') { $b.Center = $b.GradientOrigin = [System.Windows.Point]::new(0, 0); $b.RadiusX = .9; $b.RadiusY = .6 }
    }
    $b.Freeze(); $b
}

# Applique un thème : le XAML suit de lui-même (DynamicResource) ; les lignes de quotas et de tâches sont refaites par Set-Panel.
function Set-Theme($name, [bool]$night) {
    if (-not $themes.Contains("$name")) { $name = 'Cyber-néon' }
    $script:theme = $name; $script:skin = "$name $night"
    $d = [System.Windows.ResourceDictionary]::new()
    foreach ($layer in $cyber, $(if ($name -ne 'Cyber-néon') { $soft }), $themes[$name], $(if ($night) { $glassNight })) {
        if (-not $layer) { continue }
        foreach ($k in $layer.Keys) {
            $v = $layer[$k]
            $d[$k] = if ($v -is [bool]) { $v }
            elseif ($k -match 'Radius$') { [System.Windows.CornerRadius]::new($v) }
            elseif ($v -isnot [string]) { [double]$v }
            elseif ($k -cmatch 'C$') { [System.Windows.Media.ColorConverter]::ConvertFromString($v) }
            elseif ($k -match 'Pad$') { [System.Windows.ThicknessConverter]::new().ConvertFromInvariantString($v) }
            elseif ($k -match 'Font$') { [System.Windows.Media.FontFamily]::new($v) }
            elseif ($k -match 'Weight$') { [System.Windows.FontWeightConverter]::new().ConvertFromInvariantString($v) }
            else { ConvertTo-Brush $v }
        }
    }
    $d['Motion'] = [System.Windows.Visibility]$(if ($script:motion) { 'Visible' } else { 'Collapsed' })   # éléments qui n'existent que pour l'animation
    $win.Resources.MergedDictionaries.Clear(); $win.Resources.MergedDictionaries.Add($d)
    $ui.Panel.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Page')   # « Verre » le remplace ensuite (Set-Backdrop)
    Set-Clip
    foreach ($p in $ui.Picks.Children) { $p.IsChecked = $p.Content -eq $name }
}
# Les taches ne débordent pas des coins arrondis.
function Set-Clip { $r = $win.Resources['PanelRadius'].TopLeft; $ui.Aura.Clip = [System.Windows.Media.RectangleGeometry]::new([System.Windows.Rect]::new($ui.Root.RenderSize), $r, $r) }
function Format-Case($s) { if ($win.Resources['Hud']) { "$s".ToUpper() } else { "$s" } }

# Toutes les couleurs viennent du thème. Les boucles d'animation ne tournent que si leur élément est visible (déclencheurs IsVisible) : panneau fermé, rien ne tourne.
$win = [System.Windows.Markup.XamlReader]::Parse(@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Claude" Width="428" SizeToContent="Height" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize" WindowStartupLocation="Manual" Left="-5000" Top="0"
        TextOptions.TextFormattingMode="Display" UseLayoutRounding="True">
  <Window.Resources>
    <BackEase x:Key="Spring" Amplitude=".8"/>
    <ElasticEase x:Key="Jelly" Oscillations="2" Springiness="5"/>

    <Style x:Key="Label" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="{DynamicResource LabelFont}"/>
      <Setter Property="FontSize" Value="{DynamicResource LabelSize}"/>
      <Setter Property="FontWeight" Value="{DynamicResource LabelWeight}"/>
      <Setter Property="Foreground" Value="{DynamicResource Body}"/>
      <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
    </Style>
    <Style x:Key="Small" TargetType="TextBlock" BasedOn="{StaticResource Label}">
      <Setter Property="FontSize" Value="{DynamicResource SmallSize}"/>
      <Setter Property="FontWeight" Value="Normal"/>
      <Setter Property="Foreground" Value="{DynamicResource Subtle}"/>
    </Style>

    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{DynamicResource Nav}"/>
      <Setter Property="FontFamily" Value="{DynamicResource LabelFont}"/>
      <Setter Property="FontSize" Value="{DynamicResource ButtonSize}"/>
      <Setter Property="FontWeight" Value="{DynamicResource LabelWeight}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="8,0,0,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid RenderTransformOrigin=".5,.5">
              <Grid.RenderTransform><ScaleTransform x:Name="s"/></Grid.RenderTransform>
              <Border x:Name="b" Background="{DynamicResource Button}" BorderBrush="{DynamicResource ButtonLine}" BorderThickness="{DynamicResource ButtonLinePad}" CornerRadius="{DynamicResource ButtonRadius}" Padding="13,8">
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Border>
              <Border x:Name="glow" Opacity="0" IsHitTestVisible="False" BorderBrush="{DynamicResource HoverLine}" BorderThickness="{DynamicResource ButtonLinePad}" CornerRadius="{DynamicResource ButtonRadius}">
                <Border.Effect><DropShadowEffect Color="{DynamicResource HoverC}" BlurRadius="15" ShadowDepth="0" Opacity=".9"/></Border.Effect>
              </Border>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Trigger.EnterActions><BeginStoryboard><Storyboard>
                  <DoubleAnimation Storyboard.TargetName="glow" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.15"/>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleX" To="1.05" Duration="0:0:0.25" EasingFunction="{StaticResource Spring}"/>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleY" To="1.05" Duration="0:0:0.25" EasingFunction="{StaticResource Spring}"/>
                </Storyboard></BeginStoryboard></Trigger.EnterActions>
                <Trigger.ExitActions><BeginStoryboard><Storyboard>
                  <DoubleAnimation Storyboard.TargetName="glow" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.25"/>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.2"/>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.2"/>
                </Storyboard></BeginStoryboard></Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Trigger.EnterActions><BeginStoryboard><Storyboard>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleX" To=".92" Duration="0:0:0.08"/>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleY" To=".86" Duration="0:0:0.08"/>
                </Storyboard></BeginStoryboard></Trigger.EnterActions>
                <Trigger.ExitActions><BeginStoryboard><Storyboard>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.6" EasingFunction="{StaticResource Jelly}"/>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.6" EasingFunction="{StaticResource Jelly}"/>
                </Storyboard></BeginStoryboard></Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{DynamicResource AccentBright}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Un thème dans le sélecteur : son logo, son nom, un anneau autour de celui qui est actif. -->
    <Style TargetType="RadioButton">
      <Setter Property="Foreground" Value="{DynamicResource Body}"/>
      <Setter Property="FontFamily" Value="{DynamicResource SansFont}"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <StackPanel Background="Transparent">
              <Grid Width="44" Height="44" RenderTransformOrigin=".5,.5">
                <Grid.RenderTransform><ScaleTransform x:Name="s"/></Grid.RenderTransform>
                <Ellipse x:Name="on" StrokeThickness="2" Stroke="{DynamicResource Busy}" Opacity="0"/>
                <Image Source="{TemplateBinding Tag}" Width="32" Height="32" RenderOptions.BitmapScalingMode="HighQuality"/>
              </Grid>
              <ContentPresenter HorizontalAlignment="Center" Margin="0,3,0,0"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="on" Property="Opacity" Value="1"/>
                <Setter Property="Foreground" Value="{DynamicResource Fg}"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter Property="Foreground" Value="{DynamicResource Busy}"/></Trigger>
              <Trigger Property="IsMouseOver" Value="True">
                <Trigger.EnterActions><BeginStoryboard><Storyboard>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleX" To="1.14" Duration="0:0:0.25" EasingFunction="{StaticResource Spring}"/>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleY" To="1.14" Duration="0:0:0.25" EasingFunction="{StaticResource Spring}"/>
                </Storyboard></BeginStoryboard></Trigger.EnterActions>
                <Trigger.ExitActions><BeginStoryboard><Storyboard>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.2"/>
                  <DoubleAnimation Storyboard.TargetName="s" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.2"/>
                </Storyboard></BeginStoryboard></Trigger.ExitActions>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Jauge : une vraie ProgressBar ; animer sa valeur fait avancer ensemble la barre et le nombre. -->
    <Style TargetType="ProgressBar">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid>
              <Border x:Name="PART_Track" Background="{DynamicResource Field}" CornerRadius="{DynamicResource BarRadius}"/>
              <Grid x:Name="PART_Indicator" HorizontalAlignment="Left">
                <Border Background="{TemplateBinding Foreground}" CornerRadius="{DynamicResource BarRadius}">
                  <Border.Effect><DropShadowEffect Color="{Binding Glow}" BlurRadius="10" ShadowDepth="0" Opacity="{DynamicResource BarGlow}"/></Border.Effect>
                </Border>
                <Border Background="{DynamicResource BarGloss}" CornerRadius="{DynamicResource BarRadius}"/>
                <Border x:Name="sheen" Visibility="{DynamicResource Motion}" CornerRadius="{DynamicResource BarRadius}">
                  <Border.Background>
                    <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                      <LinearGradientBrush.RelativeTransform><TranslateTransform X="-1"/></LinearGradientBrush.RelativeTransform>
                      <GradientStop Color="#00FFFFFF" Offset=".25"/><GradientStop Color="#99FFFFFF" Offset=".5"/><GradientStop Color="#00FFFFFF" Offset=".75"/>
                    </LinearGradientBrush>
                  </Border.Background>
                </Border>
              </Grid>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger SourceName="sheen" Property="IsVisible" Value="True">
                <Trigger.EnterActions><BeginStoryboard x:Name="sweep"><Storyboard RepeatBehavior="Forever" Duration="0:0:3.6" Timeline.DesiredFrameRate="40">
                  <DoubleAnimation Storyboard.TargetName="sheen" Storyboard.TargetProperty="(Border.Background).(Brush.RelativeTransform).(TranslateTransform.X)" From="-1" To="1" BeginTime="0:0:1.2" Duration="0:0:1.4"/>
                </Storyboard></BeginStoryboard></Trigger.EnterActions>
                <Trigger.ExitActions><RemoveStoryboard BeginStoryboardName="sweep"/></Trigger.ExitActions>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <DataTemplate x:Key="Quota">
      <StackPanel Margin="0,0,0,18">
        <Grid>
          <TextBlock Text="{Binding Label}" Style="{StaticResource Label}" VerticalAlignment="Bottom" Margin="0,0,80,3"/>
          <TextBlock x:Name="Num" Text="{Binding Value, ElementName=Bar, StringFormat={}{0:0} %}" Foreground="{Binding Brush}" HorizontalAlignment="Right"
                     FontFamily="{DynamicResource NumFont}" FontSize="{DynamicResource NumSize}" FontWeight="{DynamicResource NumWeight}" RenderTransformOrigin="1,.6"/>
        </Grid>
        <ProgressBar x:Name="Bar" Maximum="100" Foreground="{Binding Bar}" Height="{DynamicResource BarHeight}" Margin="0,6,0,8"/>
        <TextBlock Text="{Binding Reset}" Style="{StaticResource Small}"/>
      </StackPanel>
    </DataTemplate>

    <DataTemplate x:Key="Task">
      <Border x:Name="Row" Background="Transparent" BorderBrush="{DynamicResource Divider}" BorderThickness="{Binding Rule}" Padding="0,10">
        <Grid>
          <Grid.RenderTransform><TranslateTransform x:Name="slide"/></Grid.RenderTransform>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <Grid Width="8" Height="8" Margin="0,5,12,0" VerticalAlignment="Top">
            <Grid x:Name="Wave" Visibility="Collapsed">
              <Ellipse x:Name="ring" Visibility="{DynamicResource Motion}" Fill="{Binding Brush}" Opacity="0" RenderTransformOrigin=".5,.5">
                <Ellipse.RenderTransform><ScaleTransform/></Ellipse.RenderTransform>
              </Ellipse>
            </Grid>
            <Ellipse Fill="{Binding Brush}"/>
          </Grid>
          <StackPanel Grid.Column="1">
            <TextBlock Text="{Binding Name}" Foreground="{DynamicResource Fg}" FontSize="13" FontWeight="Medium" TextTrimming="CharacterEllipsis"/>
            <TextBlock Text="{Binding Meta}" Style="{StaticResource Small}" Foreground="{DynamicResource Body}" Margin="0,3,0,0"/>
          </StackPanel>
          <Border Grid.Column="2" Background="{DynamicResource Chip}" BorderBrush="{DynamicResource ChipLine}" BorderThickness="1" CornerRadius="{DynamicResource ChipRadius}" Padding="8,3" Margin="12,0,0,0" VerticalAlignment="Center">
            <TextBlock Text="{Binding Chip}" Style="{StaticResource Small}" Foreground="{Binding Brush}"/>
          </Border>
        </Grid>
      </Border>
      <DataTemplate.Triggers>
        <DataTrigger Binding="{Binding Busy}" Value="True"><Setter TargetName="Wave" Property="Visibility" Value="Visible"/></DataTrigger>
        <Trigger SourceName="ring" Property="IsVisible" Value="True">
          <Trigger.EnterActions><BeginStoryboard x:Name="pulse"><Storyboard RepeatBehavior="Forever" Duration="0:0:1.8" Timeline.DesiredFrameRate="40">
            <DoubleAnimation Storyboard.TargetName="ring" Storyboard.TargetProperty="Opacity" From=".6" To="0" Duration="0:0:1.4"/>
            <DoubleAnimation Storyboard.TargetName="ring" Storyboard.TargetProperty="(UIElement.RenderTransform).(ScaleTransform.ScaleX)" From="1" To="3" Duration="0:0:1.4"/>
            <DoubleAnimation Storyboard.TargetName="ring" Storyboard.TargetProperty="(UIElement.RenderTransform).(ScaleTransform.ScaleY)" From="1" To="3" Duration="0:0:1.4"/>
          </Storyboard></BeginStoryboard></Trigger.EnterActions>
          <Trigger.ExitActions><RemoveStoryboard BeginStoryboardName="pulse"/></Trigger.ExitActions>
        </Trigger>
        <Trigger SourceName="Row" Property="IsMouseOver" Value="True">
          <Trigger.EnterActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="slide" Storyboard.TargetProperty="X" To="4" Duration="0:0:0.25" EasingFunction="{StaticResource Spring}"/></Storyboard></BeginStoryboard></Trigger.EnterActions>
          <Trigger.ExitActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="slide" Storyboard.TargetProperty="X" To="0" Duration="0:0:0.2"/></Storyboard></BeginStoryboard></Trigger.ExitActions>
        </Trigger>
      </DataTemplate.Triggers>
    </DataTemplate>
  </Window.Resources>

  <Grid>
    <!-- 24 px de marge : place pour l'ombre et le rebond d'ouverture. -->
    <Grid x:Name="Root" Margin="24" RenderTransformOrigin=".85,1">
      <Grid.RenderTransform>
        <TransformGroup><ScaleTransform x:Name="Zoom"/><TranslateTransform x:Name="Lift"/></TransformGroup>
      </Grid.RenderTransform>
      <Border x:Name="Panel" CornerRadius="{DynamicResource PanelRadius}">
        <Border.Effect><DropShadowEffect Color="{DynamicResource ShadowC}" BlurRadius="{DynamicResource ShadowBlur}" ShadowDepth="{DynamicResource ShadowDepth}" Direction="270" Opacity="{DynamicResource ShadowOpacity}"/></Border.Effect>
      </Border>
      <Grid x:Name="Aura">
        <Ellipse x:Name="Blob1" Fill="{DynamicResource Blob1}" Width="420" Height="420" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="-190,-200,0,0"><Ellipse.RenderTransform><TranslateTransform/></Ellipse.RenderTransform></Ellipse>
        <Ellipse x:Name="Blob2" Fill="{DynamicResource Blob2}" Width="380" Height="380" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,-60,-190,0"><Ellipse.RenderTransform><TranslateTransform/></Ellipse.RenderTransform></Ellipse>
        <Ellipse x:Name="Blob3" Fill="{DynamicResource Blob3}" Width="360" Height="360" HorizontalAlignment="Left" VerticalAlignment="Bottom" Margin="-120,0,0,-210"><Ellipse.RenderTransform><TranslateTransform/></Ellipse.RenderTransform></Ellipse>
      </Grid>
      <Border Background="{DynamicResource Halo}" CornerRadius="{DynamicResource PanelRadius}"/>
      <!-- Reflet qui suit la souris. -->
      <Border x:Name="Spot" Opacity="0" CornerRadius="{DynamicResource PanelRadius}">
        <Border.Background>
          <RadialGradientBrush MappingMode="Absolute" RadiusX="170" RadiusY="170"><GradientStop Color="{DynamicResource SpotC}" Offset="0"/><GradientStop Color="Transparent" Offset="1"/></RadialGradientBrush>
        </Border.Background>
      </Border>
      <Border BorderBrush="{DynamicResource Edge}" BorderThickness="1" CornerRadius="{DynamicResource PanelRadius}"/>
      <Border Margin="1" BorderBrush="{DynamicResource Rim}" BorderThickness="1.5" CornerRadius="{DynamicResource PanelRadius}"/>
      <Border x:Name="TopLine" Height="1" VerticalAlignment="Top" Margin="12,0" Background="{DynamicResource TopLine}"/>

      <StackPanel Margin="24" TextElement.FontFamily="{DynamicResource SansFont}">
        <Grid x:Name="Head" Margin="0,0,0,22">
          <TextBlock x:Name="Title" VerticalAlignment="Center" FontFamily="{DynamicResource LabelFont}" FontSize="{DynamicResource TitleSize}" FontWeight="{DynamicResource TitleWeight}" Foreground="{DynamicResource Title}"/>
          <Border x:Name="PlanBadge" HorizontalAlignment="Right" VerticalAlignment="Center" Background="{DynamicResource BadgeFill}" BorderBrush="{DynamicResource BadgeLine}" BorderThickness="1" CornerRadius="{DynamicResource BadgeRadius}" Padding="10,2">
            <TextBlock x:Name="Plan" Style="{StaticResource Small}" Foreground="{DynamicResource BadgeFg}"/>
          </Border>
        </Grid>

        <Border x:Name="QuotaCard" Background="{DynamicResource Card}" BorderBrush="{DynamicResource CardLine}" BorderThickness="{DynamicResource CardLinePad}" CornerRadius="{DynamicResource CardRadius}" Padding="{DynamicResource QuotaPad}" Margin="{DynamicResource GapPad}">
          <ItemsControl x:Name="Quotas" ItemTemplate="{StaticResource Quota}" Focusable="False"/>
        </Border>
        <TextBlock x:Name="Err" Style="{StaticResource Label}" Foreground="{DynamicResource Warning}" TextWrapping="Wrap" Margin="0,0,0,18"/>

        <TextBlock x:Name="TasksLabel" Style="{StaticResource Label}" Foreground="{DynamicResource Title}" Margin="0,6,0,12"/>
        <Border x:Name="TaskCard" Background="{DynamicResource Card}" BorderBrush="{DynamicResource CardLine}" BorderThickness="{DynamicResource CardLinePad}" CornerRadius="{DynamicResource CardRadius}" Padding="{DynamicResource TaskPad}">
          <ItemsControl x:Name="Tasks" ItemTemplate="{StaticResource Task}" Focusable="False"/>
        </Border>
        <TextBlock x:Name="Empty" Style="{StaticResource Label}" Foreground="{DynamicResource Subtle}" Margin="0,0,0,10"/>

        <Grid x:Name="Foot" Margin="0,14,0,0">
          <TextBlock x:Name="Stamp" Style="{StaticResource Small}" VerticalAlignment="Center"/>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
            <Button x:Name="Palette" Content="&#xE790;" FontFamily="Segoe Fluent Icons, Segoe MDL2 Assets" FontWeight="Normal" ToolTip="Choisir un thème" AutomationProperties.Name="Choisir un thème"/>
            <Button x:Name="Refresh"/>
            <Button x:Name="Quit"/>
          </StackPanel>
        </Grid>
      </StackPanel>

      <!-- Sélecteur de thème : posé par-dessus, juste au-dessus des boutons, pour ne pas changer la taille du panneau. -->
      <Border x:Name="Picker" Visibility="Collapsed" VerticalAlignment="Bottom" Margin="16,0,16,66" Padding="6,12,6,10" Background="{DynamicResource Page}" BorderBrush="{DynamicResource ButtonLine}" BorderThickness="1" CornerRadius="{DynamicResource ButtonRadius}" RenderTransformOrigin=".55,1">
        <Border.RenderTransform><ScaleTransform x:Name="PickZoom"/></Border.RenderTransform>
        <Border.Effect><DropShadowEffect BlurRadius="24" ShadowDepth="4" Direction="270" Opacity=".35"/></Border.Effect>
        <UniformGrid x:Name="Picks" Rows="1"/>
      </Border>
    </Grid>
    <!-- Image de l'ancien thème, qui s'efface pendant un changement (dans un Canvas : elle ne compte pas dans la taille de la fenêtre). -->
    <Canvas IsHitTestVisible="False"><Image x:Name="Old" Canvas.Right="0" Canvas.Bottom="0" Opacity="0"/></Canvas>
  </Grid>
</Window>
'@)
$ui = @{}
foreach ($n in 'Root', 'Zoom', 'Lift', 'Panel', 'Aura', 'Blob1', 'Blob2', 'Blob3', 'Spot', 'TopLine', 'Head', 'Title', 'PlanBadge', 'Plan', 'QuotaCard', 'Quotas', 'Err', 'TasksLabel', 'TaskCard', 'Tasks', 'Empty', 'Foot', 'Stamp', 'Palette', 'Refresh', 'Quit', 'Picker', 'PickZoom', 'Picks', 'Old') { $ui[$n] = $win.FindName($n) }
$script:motion = [System.Windows.SystemParameters]::ClientAreaAnimation -and -not $Check   # suit le réglage Windows « Effets d'animation » ; aperçu : images fixes
$script:barAt = @{}; $script:quotaSig = $script:taskSig = ''; $script:closing = $false
$ui.Root.add_SizeChanged({ Set-Clip })
Set-Theme 'Cyber-néon' $false

# Le jeton est celui de Claude Code en terminal / VS Code : il dure 8 h et n'est renouvelé que quand on s'en sert
# (l'application de bureau a sa propre connexion et n'y touche pas). Renvoie le problème à afficher, ou $null si utilisable.
function Get-TokenProblem($cred) {
    if (-not $cred.accessToken) { return 'connexion absente : lancez « claude auth login » dans un terminal' }
    $exp = [DateTimeOffset]::FromUnixTimeMilliseconds([long]$cred.expiresAt).LocalDateTime
    if ($exp -lt (Get-Date)) { "jeton expiré depuis $($exp.ToString('ddd HH:mm')) : utilisez Claude Code (terminal ou VS Code) pour le renouveler" }
}

function Update-Usage {
    # ponytail: point d'accès non documenté (celui derrière /usage) ; s'il change, revoir cette fonction et Get-Limits.
    # ponytail: on ne renouvelle pas le jeton nous-mêmes (ça casserait les sessions ouvertes) ; on laisse Claude Code le faire (plus bas).
    # ponytail: appel synchrone sur le fil de l'interface (gel bref toutes les 5 min) ; passer par un runspace si ça gêne.
    $script:nextFetch = (Get-Date).AddSeconds($usageEvery)
    try {
        $cred = (Get-Content "$claude\.credentials.json" -Raw | ConvertFrom-Json).claudeAiOauth
        $script:plan = "$($cred.subscriptionType)"
        if ($cred.expiresAt -ne $script:tokenExp) {   # nouveau jeton (ou premier passage) : c'est la trace d'un renouvellement réussi
            $script:tokenExp = $cred.expiresAt
            Write-Log "jeton : $(if ($cred.accessToken) { 'présent' } else { 'ABSENT' }), expire le $([DateTimeOffset]::FromUnixTimeMilliseconds([long]$cred.expiresAt).LocalDateTime.ToString('dd/MM/yy HH:mm'))"
        }
        $problem = Get-TokenProblem $cred
        if (-not $problem) {   # jeton vide ou expiré : pas d'appel (il serait refusé), on garde les derniers quotas affichés
            $script:usage = Invoke-RestMethod 'https://api.anthropic.com/api/oauth/usage' -TimeoutSec 10 `
                -Headers @{ Authorization = "Bearer $($cred.accessToken)"; 'anthropic-beta' = 'oauth-2025-04-20' }
            $script:usageErr = $null; $script:usageAt = Get-Date; $script:wait429 = 0
            $rows = (Get-Limits | ForEach-Object { "$($_.Kind)=$($_.Pct)%" }) -join ' '
            Write-Log "quotas reçus : $rows"
            $kinds = $rows -replace '=\d+%'   # liste des lignes : quand elle change (et au démarrage), on garde la réponse brute pour comprendre
            if ($kinds -ne $script:kinds) { $script:kinds = $kinds; Write-Log "réponse brute : $((ConvertTo-Json $script:usage -Depth 6 -Compress) -replace '^(.{3000}).*', '$1')" }
            return
        }
    } catch {
        $r = $_.Exception.Response; $code = [int]$r.StatusCode   # 0 : pas de réponse (réseau coupé, délai dépassé, fichier illisible)
        $hdr = ($r.Headers | Where-Object Key -match 'retry-after|ratelimit|request-id' | ForEach-Object { "$($_.Key)=$($_.Value -join ',')" }) -join ' '
        Write-Log "échec quotas : HTTP $code · $($_.Exception.Message) · $hdr · $("$($_.ErrorDetails.Message)" -replace '\s+', ' ' -replace '^(.{300}).*', '$1')"
        if ($code -eq 429) {   # trop d'appels : on espace au lieu d'insister, et on garde les derniers quotas affichés
            $ra = $r.Headers.RetryAfter
            $asked = if ($ra.Delta) { $ra.Delta.TotalSeconds } elseif ($ra.Date) { ($ra.Date - [DateTimeOffset]::Now).TotalSeconds } else { 0 }
            $script:wait429 = Get-Wait429 $script:wait429 $asked
            $script:nextFetch = (Get-Date).AddSeconds($script:wait429)
            $script:usageErr = "trop d'appels (429) : nouvel essai à $($script:nextFetch.ToString('HH:mm'))"
            return
        }
        if ($code -ne 401) { $script:usageErr = $_.Exception.Message; return }
        $problem = 'jeton refusé (401) : lancez « claude auth login » dans un terminal'
    }
    if ($problem -ne $script:usageErr) { Write-Log "jeton : $problem" }   # une ligne par changement, pas une toutes les 2 min
    $script:usageErr = $problem

    # Jeton présent mais expiré ou refusé, et aucune session pour le renouveler : un « claude -p » minimal le fait
    # (coût : quelques jetons Haiku). Une seule tentative par jeton : si elle échoue, la relancer n'y changera rien,
    # et le message ci-dessus dit quoi faire. Ne pas utiliser « claude auth status » pour ça : le 26/11/2026,
    # lancé sur un jeton expiré, il a laissé la connexion enregistrée vide.
    if (-not $cred.accessToken -or $script:renewedFor -eq $cred.expiresAt) { return }
    $script:renewedFor = $cred.expiresAt
    try {
        Start-Process claude '-p ok --model haiku' -WindowStyle Hidden -WorkingDirectory $env:TEMP
        Write-Log 'renouvellement : « claude -p ok --model haiku » lancé (réussi si une ligne « jeton : présent » suit)'
        $script:usageErr = 'jeton expiré : renouvellement en cours'
        $script:nextFetch = (Get-Date).AddSeconds(30)   # nouvel essai dans 30 s
    } catch { Write-Log "renouvellement impossible : $_" }   # claude introuvable : on garde le message
}

function Format-Reset($at) {
    if (-not $at) { return '' }
    $d = ([datetime]$at).ToLocalTime(); $left = $d - (Get-Date)
    if ($left.TotalSeconds -le 0) { '' }
    elseif ($left.TotalHours -lt 24) { Format-Case ('Reset dans {0} h {1:00}' -f [math]::Floor($left.TotalHours), $left.Minutes) }
    else { Format-Case ('Reset ' + $d.ToString('ddd dd/MM HH:mm')) }
}

function New-Row($kind, $label, $pct, $at) {
    $pct = [int][math]::Round($pct)
    $level = if ($pct -ge 80) { 'AccentBright' } elseif ($pct -ge 50) { 'Warning' } else { 'Fg' }
    $bar = $win.Resources["Bar$level"]
    [pscustomobject]@{
        Kind = $kind; Pct = $pct; Label = Format-Case $label; Reset = Format-Reset $at; Level = $level
        Brush = $win.Resources[$level]; Bar = $bar; Glow = $(if ($bar.GradientStops) { $bar.GradientStops[-1].Color } else { $bar.Color })
    }
}

# La réponse porte les quotas généraux en clés fixes (five_hour, seven_day) et/ou dans « limits »,
# une liste de lignes typées par « kind » ; les quotas par modèle (Fable…) sont les lignes weekly_scoped.
function Get-Limits {
    $u = $script:usage; if (-not $u) { return }
    $lim = @($u.limits | Where-Object { $_ })
    $ses = $lim | Where-Object kind -eq 'session' | Select-Object -First 1
    $all = $lim | Where-Object kind -eq 'weekly_all' | Select-Object -First 1
    if ($ses) { New-Row session 'Session 5 h' $ses.percent $ses.resets_at }
    elseif ($null -ne $u.five_hour.utilization) { New-Row session 'Session 5 h' $u.five_hour.utilization $u.five_hour.resets_at }
    if ($all) { New-Row weekly_all 'Semaine · tous modèles' $all.percent $all.resets_at }
    elseif ($null -ne $u.seven_day.utilization) { New-Row weekly_all 'Semaine · tous modèles' $u.seven_day.utilization $u.seven_day.resets_at }
    foreach ($l in $lim | Where-Object { $_.kind -notin 'session', 'weekly_all' }) {
        $scope = @($l.scope.model.display_name, $l.scope.surface.display_name, $l.kind) | Where-Object { $_ } | Select-Object -First 1
        New-Row $l.kind $(if ($l.kind -eq 'weekly_scoped') { "Semaine · $scope" } else { $scope }) $l.percent $l.resets_at
    }
    if (-not $lim) {
        foreach ($m in 'opus', 'sonnet') {
            $v = $u."seven_day_$m"
            if ($null -ne $v.utilization) { New-Row weekly_scoped "Semaine · $m" $v.utilization $v.resets_at }
        }
    }
}

function Get-Sessions {
    $rows = foreach ($f in Get-ChildItem "$claude\sessions\*.json" -ErrorAction SilentlyContinue) {
        try { $s = Get-Content $f -Raw | ConvertFrom-Json } catch { continue }   # fichier en cours d'écriture
        if (-not (Get-Process -Id $s.pid -ErrorAction SilentlyContinue)) { continue }   # fichier orphelin
        $min = [int]([DateTimeOffset]::UtcNow - [DateTimeOffset]::FromUnixTimeMilliseconds($s.statusUpdatedAt)).TotalMinutes
        $for = if ($min -lt 1) { '<1 min' } elseif ($min -lt 60) { "$min min" } else { '{0} h {1:00}' -f [math]::Floor($min / 60), ($min % 60) }
        $chip, $brush = switch ($s.status) { 'busy' { 'En cours', 'Busy' } 'idle' { 'En attente', 'Subtle' } default { "$_", 'Warning' } }
        [pscustomobject]@{
            Busy = $s.status -eq 'busy'; Name = $s.name; Chip = Format-Case $chip; Rule = '0,1,0,0'; Brush = $win.Resources[$brush]
            Meta = Format-Case ('{0} · {1} · {2}' -f ($s.entrypoint -replace '^claude-'), $for, (Split-Path $s.cwd -Leaf))   # dossier en dernier : c'est lui qu'on tronque
        }
    }
    $rows | Sort-Object Busy -Descending
}

# Limite montrée par l'icône : le quota 5 h quand le serveur l'envoie, sinon la limite la plus entamée
# (le 26/11/2026 le serveur renvoyait « five_hour: null » : sans ce repli l'icône restait grise).
function Get-MainLimit($limits) {
    $five = $limits | Where-Object Kind -eq 'session'
    if ($five) { $five } else { $limits | Sort-Object Pct -Descending | Select-Object -First 1 }
}

# Logo aux couleurs du thème ($logos) : disque, anneau-jauge = limite principale consommée (voir Get-MainLimit), losange central = niveau d'alerte.
# Dessiné en 32 px ; les autres tailles servent au sélecteur et à l'aperçu.
function New-Logo($pct, $level, $size = 32, $name = $script:theme) {
    $ink = @{}; $hex = -split $logos[$name]; $i = 0
    foreach ($k in 'Disc', 'Track', 'Arc', 'Fg', 'Warning', 'AccentBright', 'Subtle') { $ink[$k] = [System.Drawing.SolidBrush]::new([System.Drawing.ColorTranslator]::FromHtml($hex[$i++])) }
    $bmp = [System.Drawing.Bitmap]::new($size, $size); $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.ScaleTransform($size / 32, $size / 32)
    $g.FillEllipse($ink.Disc, 0, 0, 31, 31)
    $ring = [System.Drawing.RectangleF]::new(3.5, 3.5, 24, 24)
    $g.DrawEllipse([System.Drawing.Pen]::new($ink.Track, 4), $ring)
    if ($pct) {
        $pen = [System.Drawing.Pen]::new($ink.Arc, 4); $pen.StartCap = $pen.EndCap = 'Round'
        $g.DrawArc($pen, $ring, -90, [math]::Min($pct, 100) * 3.6)
    }
    $g.FillPolygon($ink[$level], [System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(15.5, 9.5), [System.Drawing.PointF]::new(21.5, 15.5),
            [System.Drawing.PointF]::new(15.5, 21.5), [System.Drawing.PointF]::new(9.5, 15.5)))
    $g.Dispose(); $bmp
}

foreach ($name in $themes.Keys) {
    $mem = [IO.MemoryStream]::new(); (New-Logo 65 'Fg' 96 $name).Save($mem, [System.Drawing.Imaging.ImageFormat]::Png); $mem.Position = 0
    [void]$ui.Picks.Children.Add([System.Windows.Controls.RadioButton]@{ Content = $name; Tag = [System.Windows.Media.Imaging.BitmapFrame]::Create($mem, 'None', 'OnLoad'); IsChecked = $name -eq $script:theme })
}

function Set-Panel($limits, $sessions) {
    $hud = $win.Resources['Hud']; $busy = @($sessions | Where-Object Busy).Count
    if ($sessions -and $win.Resources['CardLinePad'].Top) { @($sessions)[0].Rule = '0' }   # dans une carte, pas de filet au-dessus de la première ligne
    # Listes refaites seulement si leur contenu change : sinon les animations repartiraient toutes les 5 s.
    $sig = $script:skin + ($limits | ForEach-Object { "|$($_.Label) $($_.Pct) $($_.Reset)" })
    if ($sig -ne $script:quotaSig) { $script:quotaSig = $sig; $ui.Quotas.ItemsSource = [object[]]$limits; Start-Bars }
    $sig = $script:skin + ($sessions | ForEach-Object { "|$($_.Name) $($_.Chip) $($_.Meta)" })
    if ($sig -ne $script:taskSig) { $script:taskSig = $sig; $ui.Tasks.ItemsSource = [object[]]$sessions }

    $ui.Err.Text = if ($script:usageErr) { Format-Case "⚠ $($script:usageErr)" } else { '' }
    $ui.Err.Visibility = if ($script:usageErr) { 'Visible' } else { 'Collapsed' }
    $ui.QuotaCard.Visibility = if ($limits) { 'Visible' } else { 'Collapsed' }
    $ui.TaskCard.Visibility = if ($sessions) { 'Visible' } else { 'Collapsed' }
    $ui.Empty.Visibility = if ($sessions) { 'Collapsed' } else { 'Visible' }
    $ui.Empty.Text = Format-Case 'Aucune session ouverte'
    $ui.Title.Text = if ($hud) { '● [ CLAUDE · QUOTAS ]' } else { 'Claude' }
    $ui.TasksLabel.Text = if ($hud) { "● [ TÂCHES · $busy EN COURS ]" } else { "Tâches · $busy en cours" }
    $ui.Refresh.Content = Format-Case 'Actualiser'; $ui.Quit.Content = Format-Case 'Quitter'
    $ui.Plan.Text = if ($hud) { $script:plan.ToUpper() } else { (Get-Culture).TextInfo.ToTitleCase($script:plan) }
    $ui.PlanBadge.Visibility = if ($script:plan) { 'Visible' } else { 'Collapsed' }
    # Heure des derniers quotas réellement reçus (avec la date s'ils ne sont pas du jour).
    $ui.Stamp.Text = if (-not $script:usageAt) { 'MAJ —' } else { 'MAJ ' + $script:usageAt.ToString($(if ($script:usageAt.Date -eq (Get-Date).Date) { 'HH:mm' } else { 'dd/MM HH:mm' })) }
}

# --- Animations ---------------------------------------------------------------------------------------------------------
$opacity = [System.Windows.UIElement]::OpacityProperty
$moveX = [System.Windows.Media.TranslateTransform]::XProperty; $moveY = [System.Windows.Media.TranslateTransform]::YProperty
$scaleX = [System.Windows.Media.ScaleTransform]::ScaleXProperty; $scaleY = [System.Windows.Media.ScaleTransform]::ScaleYProperty
$barValue = [System.Windows.Controls.ProgressBar]::ValueProperty
$smooth = [System.Windows.Media.Animation.QuarticEase]::new(); $spring = [System.Windows.Media.Animation.BackEase]@{ Amplitude = .6 }

function Start-Move($target, $prop, [double]$from, [double]$to, $ms, $delay = 0, $ease = $smooth) {
    $target.BeginAnimation($prop, $null); $target.SetValue($prop, $from)   # valeur tenue pendant le délai
    $m = [System.Windows.Media.Animation.DoubleAnimation]::new($from, $to, [timespan]::FromMilliseconds($ms))
    $m.BeginTime = [timespan]::FromMilliseconds($delay); $m.EasingFunction = $ease
    $target.BeginAnimation($prop, $m)
}

# Remplit les jauges : depuis zéro ($replay) ou depuis l'ancienne valeur ; le nombre rebondit à l'arrivée.
function Start-Bars([switch]$replay) {
    if (-not $win.IsVisible) { return }   # Show-Panel s'en charge à l'ouverture
    $ui.Quotas.UpdateLayout(); $i = 0
    foreach ($row in $ui.Quotas.ItemsSource) {
        $cell = $ui.Quotas.ItemContainerGenerator.ContainerFromItem($row); [void]$cell.ApplyTemplate()
        $bar = $ui.Quotas.ItemTemplate.FindName('Bar', $cell); $num = $ui.Quotas.ItemTemplate.FindName('Num', $cell)
        $zoom = $num.RenderTransform = [System.Windows.Media.ScaleTransform]::new()   # celui du modèle est gelé
        $from = if ($replay) { 0 } else { [double]$script:barAt[$row.Kind + $row.Label] }
        $script:barAt[$row.Kind + $row.Label] = $row.Pct
        if (-not $script:motion -or $from -eq $row.Pct) { $bar.Value = $row.Pct; continue }
        $delay = 120 + 90 * $i++
        Start-Move $bar $barValue $from $row.Pct 1000 $delay
        Start-Move $zoom $scaleX 1.22 1 450 ($delay + 520) $spring; Start-Move $zoom $scaleY 1.22 1 450 ($delay + 520) $spring
        $zoom.ScaleX = $zoom.ScaleY = 1   # taille normale en attendant le rebond
    }
}

# Taches de couleur qui dérivent (thèmes Aura), ligne du haut qui respire (Cyber-néon). Arrêté à la fermeture.
function Start-Aura([bool]$on) {
    $on = $on -and $script:motion
    foreach ($t in @($ui.Blob1.RenderTransform, 90, 60, 9), @($ui.Blob2.RenderTransform, -110, 80, 12), @($ui.Blob3.RenderTransform, 120, -70, 10)) {
        Start-Loop $t[0] $moveX 0 $t[1] $t[3] ($on -and $win.Resources['Aura']); Start-Loop $t[0] $moveY 0 $t[2] ($t[3] * .7) ($on -and $win.Resources['Aura'])
    }
    Start-Loop $ui.TopLine $opacity 1 .35 2.2 ($on -and $win.Resources['Hud'])
}
function Start-Loop($target, $prop, $from, $to, $sec, $on) {
    if (-not $on) { $target.BeginAnimation($prop, $null); return }
    $m = [System.Windows.Media.Animation.DoubleAnimation]::new($from, $to, [timespan]::FromSeconds($sec))
    $m.AutoReverse = $true; $m.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
    $m.EasingFunction = [System.Windows.Media.Animation.SineEase]@{ EasingMode = 'EaseInOut' }
    [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($m, 30)
    $target.BeginAnimation($prop, $m)
}

# Ouverture : le panneau jaillit du coin de l'icône, puis les lignes arrivent l'une après l'autre.
function Start-Enter {
    Start-Move $ui.Root $opacity 0 1 160
    foreach ($p in $scaleX, $scaleY) { Start-Move $ui.Zoom $p .9 1 420 0 $spring }
    Start-Move $ui.Lift $moveY 34 0 420 0 $spring
    $rows = @($ui.Head) + @($ui.Quotas, $ui.Tasks | ForEach-Object { $list = $_; $list.ItemsSource | Where-Object { $_ } | ForEach-Object { $list.ItemContainerGenerator.ContainerFromItem($_) } }) + @($ui.Foot)
    $i = 0
    foreach ($r in $rows | Where-Object { $_ }) {
        $r.RenderTransform = [System.Windows.Media.TranslateTransform]::new()
        Start-Move $r $opacity 0 1 260 (60 + 45 * $i); Start-Move $r.RenderTransform $moveY 18 0 460 (60 + 45 * $i) $spring
        $i++
    }
}

# Ouvre ou ferme le sélecteur de thème ; il reste ouvert après un choix, pour comparer.
function Set-Picker([bool]$open) {
    $ui.Picker.Visibility = if ($open) { 'Visible' } else { 'Collapsed' }
    if (-not $open -or -not $script:motion) { return }
    Start-Move $ui.Picker $opacity 0 1 140
    foreach ($p in $scaleX, $scaleY) { Start-Move $ui.PickZoom $p .8 1 320 0 $spring }
    $i = 0
    foreach ($c in $ui.Picks.Children) { $c.RenderTransform = [System.Windows.Media.TranslateTransform]::new(); Start-Move $c.RenderTransform $moveY 16 0 420 (40 * $i) $spring; Start-Move $c $opacity 0 1 200 (40 * $i++) }
}

# --- Fond du thème Verre ------------------------------------------------------------------------------------------------
# Image de l'écran à l'emplacement du panneau (380 px de large, 16 px du bord), prise juste avant l'ouverture ; reste en mémoire, jamais enregistrée.
# ponytail: fond figé pendant que le panneau est ouvert ; l'acrylique en direct de Windows ne sait pas faire ces arrondis ni cette ombre.
function Get-Screen {
    $a = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea; $wa = [System.Windows.SystemParameters]::WorkArea; $k = $a.Width / $wa.Width
    $bmp = [System.Drawing.Bitmap]::new([int](380 * $k), [int](($wa.Height - 16) * $k)); $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen([int]($a.Right - 396 * $k), $a.Top, 0, 0, $bmp.Size); $g.Dispose(); $bmp
}

# Fond plutôt sombre ? (moyenne du bas de l'image, là où se pose le panneau)
function Test-Night($bmp) {
    if (-not $bmp) { return $false }
    $h = [math]::Min($bmp.Height, [int]($bmp.Width * 1.6)); $mini = [System.Drawing.Bitmap]::new(8, 8); $g = [System.Drawing.Graphics]::FromImage($mini)
    $g.InterpolationMode = 'HighQualityBicubic'
    $g.DrawImage($bmp, [System.Drawing.Rectangle]::new(0, 0, 8, 8), 0, $bmp.Height - $h, $bmp.Width, $h, 'Pixel'); $g.Dispose()
    $sum = 0; foreach ($x in 0..7) { foreach ($y in 0..7) { $c = $mini.GetPixel($x, $y); $sum += .2126 * $c.R + .7152 * $c.G + .0722 * $c.B } }
    $mini.Dispose(); $sum / 64 -lt 120
}

# Couleurs ravivées puis flou, à demi-résolution ; l'image est ancrée en bas à droite pour rester alignée quand le panneau change de hauteur.
function Set-Backdrop($bmp) {
    if (-not $bmp) { return }   # pas d'image : le fond uni du thème reste
    $w = 190; $h = [int]($bmp.Height * 190 / $bmp.Width)
    $half = [System.Drawing.Bitmap]::new($w, $h); $g = [System.Drawing.Graphics]::FromImage($half); $g.InterpolationMode = 'HighQualityBilinear'
    $s = 1.7; $r, $v, $b = (.2126 * (1 - $s)), (.7152 * (1 - $s)), (.0722 * (1 - $s))   # matrice de saturation
    $attr = [System.Drawing.Imaging.ImageAttributes]::new()
    $attr.SetColorMatrix([System.Drawing.Imaging.ColorMatrix]::new([single[][]]@([single[]](($r + $s), $r, $r, 0, 0), [single[]]($v, ($v + $s), $v, 0, 0), [single[]]($b, $b, ($b + $s), 0, 0), [single[]](0, 0, 0, 1, 0), [single[]](0, 0, 0, 0, 1))))
    $g.DrawImage($bmp, [System.Drawing.Rectangle]::new(0, 0, $w, $h), 0, 0, $bmp.Width, $bmp.Height, 'Pixel', $attr); $g.Dispose()
    $ms = [IO.MemoryStream]::new(); $half.Save($ms, [System.Drawing.Imaging.ImageFormat]::Bmp); $half.Dispose(); $ms.Position = 0
    $img = [System.Windows.Media.Imaging.BitmapFrame]::Create($ms, 'None', 'OnLoad')
    $vis = [System.Windows.Media.DrawingVisual]::new(); $vis.Effect = [System.Windows.Media.Effects.BlurEffect]@{ Radius = 46 }
    $dc = $vis.RenderOpen(); $dc.DrawImage($img, [System.Windows.Rect]::new(-50, -50, 480, 2 * $h + 100)); $dc.Close()   # déborde de 50 px : pas de bord délavé
    $blur = [System.Windows.Media.Imaging.RenderTargetBitmap]::new($w, $h, 48, 48, [System.Windows.Media.PixelFormats]::Pbgra32); $blur.Render($vis)
    $ui.Panel.Background = [System.Windows.Media.ImageBrush]@{ ImageSource = $blur; Stretch = 'None'; AlignmentX = 'Right'; AlignmentY = 'Bottom' }
}

function Set-Skin($name) {
    $glass = $themes["$name"].Backdrop
    Set-Theme $name ($glass -and (Test-Night $script:screen))
    if ($glass) { Set-Backdrop $script:screen }
}

# Photo de la fenêtre (changement de thème, aperçu).
function Get-Shot($k) {
    $shot = [System.Windows.Media.Imaging.RenderTargetBitmap]::new([int]($win.ActualWidth * $k), [int]($win.ActualHeight * $k), 96 * $k, 96 * $k, [System.Windows.Media.PixelFormats]::Pbgra32)
    $shot.Render($win); $shot
}

if ($Check) {
    $ErrorActionPreference = 'Stop'
    foreach ($t in @($soft, $glassNight) + $themes.Values) { foreach ($k in $t.Keys) { if (-not $cyber.ContainsKey($k)) { throw "thème : clé inconnue « $k »" } } }
    $in2h = (Get-Date).AddHours(2.2).ToUniversalTime().ToString('o'); $in3d = (Get-Date).AddDays(3).ToUniversalTime().ToString('o')
    # Forme ancienne : clés fixes seulement.
    $script:usage = [pscustomobject]@{ five_hour = @{ utilization = 12.4; resets_at = $in2h }; seven_day = @{ utilization = 30 }; seven_day_opus = $null; seven_day_sonnet = @{ utilization = 5 } }
    $old = @(Get-Limits)
    if (($old.Label -join '|') -ne 'SESSION 5 H|SEMAINE · TOUS MODÈLES|SEMAINE · SONNET' -or $old[0].Pct -ne 12) { throw "forme ancienne : $($old.Label -join '|')" }
    # Forme actuelle : clés fixes + lignes « limits » (pas de doublon attendu).
    $script:usage = [pscustomobject]@{
        five_hour = @{ utilization = 42.4; resets_at = $in2h }; seven_day = @{ utilization = 63; resets_at = $in3d }
        limits = @(
            @{ kind = 'session'; percent = 42.4; resets_at = $in2h },
            @{ kind = 'weekly_all'; percent = 63; resets_at = $in3d },
            @{ kind = 'weekly_scoped'; percent = 87; resets_at = $in3d; scope = @{ model = @{ display_name = 'Fable' } } })
    }
    $new = @(Get-Limits)
    if (($new.Label -join '|') -ne 'SESSION 5 H|SEMAINE · TOUS MODÈLES|SEMAINE · FABLE' -or $new[2].Pct -ne 87) { throw "forme actuelle : $($new.Label -join '|')" }
    if ($new[0].Reset -notmatch '^RESET DANS 2 H \d\d$') { throw "reset : $($new[0].Reset)" }

    $ms = { param($h) [DateTimeOffset]::Now.AddHours($h).ToUnixTimeMilliseconds() }
    if ((Get-TokenProblem @{ accessToken = ''; expiresAt = 0 }) -notmatch '^connexion absente') { throw 'jeton vide non détecté' }
    if ((Get-TokenProblem @{ accessToken = 'x'; expiresAt = (& $ms -1) }) -notmatch '^jeton expiré depuis') { throw 'jeton expiré non détecté' }
    if (Get-TokenProblem @{ accessToken = 'x'; expiresAt = (& $ms 1) }) { throw 'jeton valide signalé à tort' }

    if ((Get-MainLimit $new).Kind -ne 'session' -or (Get-MainLimit $new[1, 2]).Label -ne 'SEMAINE · FABLE' -or (Get-MainLimit @())) { throw 'limite principale' }
    if ("$(Get-Wait429 0 0) $(Get-Wait429 300 0) $(Get-Wait429 1800 0) $(Get-Wait429 0 3600)" -ne '300 600 1800 3600') { throw 'attente après 429' }
    $logFile = Join-Path $env:TEMP "claude-tray-check-$PID.log"; Write-Log 'essai'
    if ((Get-Content $logFile) -notmatch '^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d essai$') { throw 'journal' }
    Remove-Item $logFile

    $script:plan = 'max'; $script:usageAt = Get-Date
    $script:usageErr = Get-TokenProblem @{ accessToken = 'x'; expiresAt = (& $ms -1) }   # l'aperçu montre le cas « expiré »
    [void]@(Get-Sessions)   # lecture seulement : l'aperçu montre des tâches d'exemple
    $win.Show()

    # Planche : chaque thème posé sur un faux bureau (clair, et sombre pour la seconde version de Verre).
    $desk = { param($dark)
        $d = [System.Drawing.Bitmap]::new(428, 800); $g = [System.Drawing.Graphics]::FromImage($d); $g.SmoothingMode = 'AntiAlias'
        $cols = if ($dark) { '#10162B', '#3B1C52', '#1F5FBF', '#B8336A', '#0E7C7B' } else { '#CFE4FF', '#FFE3D1', '#3D8BFF', '#FF7A59', '#35C28E' }
        $c = $cols | ForEach-Object { [System.Drawing.ColorTranslator]::FromHtml($_) }
        $g.FillRectangle([System.Drawing.Drawing2D.LinearGradientBrush]::new([System.Drawing.Rectangle]::new(0, 0, 428, 800), $c[0], $c[1], 60), 0, 0, 428, 800)
        $g.FillEllipse([System.Drawing.SolidBrush]::new($c[2]), 190, 120, 300, 300); $g.FillEllipse([System.Drawing.SolidBrush]::new($c[3]), -90, 330, 260, 260); $g.FillEllipse([System.Drawing.SolidBrush]::new($c[4]), 220, 580, 240, 240)
        $g.Dispose(); $d }
    $skins = @($themes.Keys | ForEach-Object { , @($_, $false) }) + , @('Verre', $true)
    $sheet = [System.Drawing.Bitmap]::new(3 * 642, 2 * 1200); $g = [System.Drawing.Graphics]::FromImage($sheet); $n = 0
    foreach ($skin in $skins) {
        $d = & $desk $skin[1]; $script:screen = $d.Clone([System.Drawing.Rectangle]::new(24, 0, 380, 776), $d.PixelFormat)
        if ((Test-Night $script:screen) -ne $skin[1]) { throw 'fond clair / sombre mal reconnu' }
        Set-Skin $skin[0]
        $demo = foreach ($t in @('Refonte du panneau', 'desktop · 3 min · claude-status', 'Busy', 'En cours'), @('Relecture des notes', 'vscode · 1 h 12 · documents', 'Subtle', 'En attente')) {
            [pscustomobject]@{ Busy = $t[2] -eq 'Busy'; Name = $t[0]; Meta = Format-Case $t[1]; Chip = Format-Case $t[3]; Brush = $win.Resources[$t[2]]; Rule = '0,1,0,0' } }
        $script:usageErr = if ($n -eq 0) { Get-TokenProblem @{ accessToken = 'x'; expiresAt = (& $ms -1) } } else { $null }   # la première image montre aussi le cas « expiré »
        Set-Panel @(Get-Limits) $demo; $win.UpdateLayout(); $win.Dispatcher.Invoke([action] {}, 'ApplicationIdle')
        $enc = [System.Windows.Media.Imaging.PngBitmapEncoder]::new(); $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create((Get-Shot 1.5)))
        $mem = [IO.MemoryStream]::new(); $enc.Save($mem); $img = [System.Drawing.Image]::FromStream($mem)
        $x = 642 * ($n % 3); $y = 1200 * [math]::Floor($n / 3); $n++
        $g.DrawImage($d, $x, $y, 642, 1200); $g.DrawImage($img, $x, $y + 1200 - $img.Height, $img.Width, $img.Height)
    }
    $sheet.Save($Check); $win.Close()

    # Planche des logos, un thème par ligne : agrandis, puis tailles réelles (32 et 16 px) sur barre des tâches sombre et claire.
    $sheet = [System.Drawing.Bitmap]::new(860, 110 * $themes.Count); $g = [System.Drawing.Graphics]::FromImage($sheet); $y = 0
    $g.Clear([System.Drawing.Color]::FromArgb(32, 32, 32)); $g.FillRectangle([System.Drawing.Brushes]::WhiteSmoke, 700, 0, 160, $sheet.Height)
    foreach ($name in $themes.Keys) {
        if ((-split $logos[$name]).Count -ne 7) { throw "logo incomplet : $name" }
        $x = 10
        foreach ($l in @($null, 'Subtle'), @(8, 'Fg'), @(42, 'Fg'), @(63, 'Warning'), @(95, 'AccentBright')) { $g.DrawImage((New-Logo $l[0] $l[1] 96 $name), $x, $y + 7); $x += 106 }
        foreach ($x in 570, 720) { $g.DrawImage((New-Logo 42 'Fg' 32 $name), $x, $y + 14); $g.DrawImage((New-Logo 95 'AccentBright' 32 $name), $x + 50, $y + 14); $g.DrawImage((New-Logo 42 'Fg' 16 $name), $x + 8, $y + 70); $g.DrawImage((New-Logo 95 'AccentBright' 16 $name), $x + 58, $y + 70) }
        $y += 110
    }
    $sheet.Save(($Check -replace '\.png$', '-icone.png'))
    "OK : $Check"
    return
}

$notify = [System.Windows.Forms.NotifyIcon]@{ Visible = $true; ContextMenuStrip = [System.Windows.Forms.ContextMenuStrip]::new() }
$quit = { Write-Log 'arrêt (Quitter)'; $notify.Visible = $false; $notify.Dispose(); [Environment]::Exit(0) }
$menu = [System.Windows.Forms.ToolStripMenuItem]::new('Thème'); [void]$notify.ContextMenuStrip.Items.Add($menu)
foreach ($t in $themes.Keys) { $menu.DropDownItems.Add($t).add_Click({ Switch-Theme $this.Text }) }
$menu.add_DropDownOpening({ foreach ($i in $menu.DropDownItems) { $i.Checked = $i.Text -eq $script:theme } })
$notify.ContextMenuStrip.Items.Add('Quitter').add_Click($quit)
$script:shown = ''

function Show-State {
    if ((Get-Date) -ge $script:nextFetch) { Update-Usage }
    $limits = @(Get-Limits); $sessions = @(Get-Sessions)
    Set-Panel $limits $sessions

    $five = $limits | Where-Object Kind -eq 'session'; $week = $limits | Where-Object Kind -eq 'weekly_all'; $main = Get-MainLimit $limits
    $parts = @(
        if ($five) { "5 h : $($five.Pct) %" }
        if ($week) { "7 j : $($week.Pct) %" }
        if ($main -and $main.Kind -notin 'session', 'weekly_all') { "$(($main.Label -split ' · ')[-1]) : $($main.Pct) %" })   # ex. « FABLE : 40 % »
    $tip = "Claude — $(if ($parts) { $parts -join ' · ' } else { $script:usageErr }) · $(@($sessions | Where-Object Busy).Count) en cours"
    $notify.Text = $tip.Substring(0, [math]::Min(63, $tip.Length))   # limite de NotifyIcon.Text

    $pct = if ($main) { $main.Pct } else { $null }
    $level = if ($main) { $main.Level } else { 'Subtle' }
    if ("$pct|$level|$($script:theme)" -eq $script:shown) { return }   # rien de neuf : on ne redessine pas l'icône
    $script:shown = "$pct|$level|$($script:theme)"
    $bmp = New-Logo $pct $level
    $old = $notify.Icon
    $notify.Icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    if ($old) { [void][Win.Api]::DestroyIcon($old.Handle) }   # sinon fuite d'un handle GDI par redessin
    $bmp.Dispose()
}

function Show-Panel {
    $script:closing = $false
    if (-not $win.IsVisible) {
        if ($script:screen) { $script:screen.Dispose(); $script:screen = $null }
        try { $script:screen = Get-Screen } catch { Write-Log "fond du thème Verre indisponible : $_" }
    }
    if ($win.Resources['Backdrop']) { Set-Skin $script:theme }
    Show-State
    if ($script:motion) { $ui.Root.BeginAnimation($opacity, $null); $ui.Root.Opacity = 0 }   # pas d'éclair avant l'animation
    Set-Picker $false
    $win.Show(); $win.UpdateLayout(); [void]$win.Activate()
    Start-Bars -replay; if ($script:motion) { Start-Enter }; Start-Aura $true
}
function Hide-Panel {
    if ($script:closing -or -not $win.IsVisible) { return }
    $script:closing = $true; $script:hiddenAt = Get-Date
    if (-not $script:motion) { $win.Hide(); return }
    Start-Move $ui.Lift $moveY 0 16 130
    $m = [System.Windows.Media.Animation.DoubleAnimation]::new(0, [timespan]::FromMilliseconds(130))
    $m.add_Completed({ if ($script:closing) { $win.Hide() } })   # rouvert entre-temps : on ne cache pas
    $ui.Root.BeginAnimation($opacity, $m)
}
# Change de thème en fondu et retient le choix ; panneau fermé (menu de l'icône), il s'ouvre pour montrer le résultat.
function Switch-Theme($name) {
    try { Set-Content $themeFile $name } catch { Write-Log "thème non enregistré : $_" }
    if (-not $win.IsVisible -or $script:closing) { Set-Theme $name $false; Show-Panel; return }
    if ($script:motion) {
        $ui.Old.BeginAnimation($opacity, $null); $ui.Old.Opacity = 0
        $ui.Old.Source = Get-Shot ([System.Windows.PresentationSource]::FromVisual($win).CompositionTarget.TransformToDevice.M11)
        Start-Move $ui.Old $opacity 1 0 380
    }
    Set-Skin $name; Show-State; Start-Bars -replay; Start-Aura $true
    $ui.Stamp.Text = $name   # jusqu'à la prochaine mise à jour du panneau
}

# Panneau : ancré en bas à droite, à 16 px des bords (la fenêtre a 24 px de marge) ; se ferme quand il perd le focus ou sur Échap.
$script:hiddenAt = [datetime]::MinValue
$win.add_SizeChanged({ $wa = [System.Windows.SystemParameters]::WorkArea; $win.Left = $wa.Right - $win.ActualWidth + 8; $win.Top = $wa.Bottom - $win.ActualHeight + 8 })
$win.add_IsVisibleChanged({ if (-not $win.IsVisible) { Start-Aura $false } })
$win.add_Deactivated({ Hide-Panel })
$win.add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { if ($ui.Picker.IsVisible) { Set-Picker $false } else { Hide-Panel } } })
$win.add_Closing({ param($s, $e) $e.Cancel = $true; Hide-Panel })
$ui.Root.add_MouseMove({ param($s, $e) $ui.Spot.Background.Center = $ui.Spot.Background.GradientOrigin = $e.GetPosition($ui.Spot) })
$ui.Root.add_MouseEnter({ Start-Move $ui.Spot $opacity $ui.Spot.Opacity 1 250 })
$ui.Root.add_MouseLeave({ Start-Move $ui.Spot $opacity $ui.Spot.Opacity 0 400 })
$notify.add_MouseClick({ param($s, $e)
    # 300 ms : le clic sur l'icône retire d'abord le focus au panneau (donc le masque) ; sans ce délai il se rouvrirait aussitôt.
    if ($e.Button -eq 'Left' -and ((Get-Date) - $script:hiddenAt).TotalMilliseconds -gt 300) { Show-Panel }
})
$ui.Palette.add_Click({ Set-Picker (-not $ui.Picker.IsVisible) })
foreach ($p in $ui.Picks.Children) { $p.add_Click({ if ($this.Content -ne $script:theme) { Switch-Theme $this.Content } }) }
$ui.Root.add_PreviewMouseDown({ if ($ui.Picker.IsVisible -and -not $ui.Picker.IsMouseOver -and -not $ui.Palette.IsMouseOver) { Set-Picker $false } })   # clic ailleurs : on referme
$ui.Refresh.add_Click({ Write-Log 'actualisation manuelle'; $script:nextFetch = [datetime]::MinValue; Show-State; Start-Bars -replay })
$ui.Quit.add_Click($quit)

$timer = [System.Windows.Threading.DispatcherTimer]@{ Interval = [timespan]::FromSeconds(5) }   # sessions : lecture de fichiers locaux
$timer.add_Tick({
    try { Show-State } catch {
        $ui.Err.Text = "⚠ $_"; $ui.Err.Visibility = 'Visible'
        if ("$_" -ne $script:tickErr) { $script:tickErr = "$_"; Write-Log "erreur : $_ · $($_.ScriptStackTrace -replace '\s+', ' ')" }   # une ligne par erreur différente, pas une toutes les 5 s
    }
})
Write-Log "démarrage : pid $PID, pwsh $($PSVersionTable.PSVersion), quotas toutes les $usageEvery s"
$themeFile = Join-Path $PSScriptRoot 'claude-tray.theme'
Set-Theme (Get-Content $themeFile -ErrorAction Ignore | Select-Object -First 1) $false
Show-State; $timer.Start()
$app = [System.Windows.Application]::new(); $app.ShutdownMode = 'OnExplicitShutdown'
$app.add_DispatcherUnhandledException({ param($s, $e) $e.Handled = $true; Write-Log "erreur : $($e.Exception.Message)" })   # un raté d'animation ne doit pas arrêter l'icône
[void]$app.Run()
