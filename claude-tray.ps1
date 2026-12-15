# Claude dans la zone de notification : % de la limite 5 h sur l'icône (ou de la limite la plus entamée s'il n'y en a pas),
# clic gauche = panneau (quotas généraux, quotas par modèle, tâches en cours).
# Lancer avec PowerShell 7 (pwsh -STA). -Check fichier.png : rend le panneau avec des quotas d'exemple, sans réseau ni icône.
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

$win = [System.Windows.Markup.XamlReader]::Parse(@'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Claude" Width="412" SizeToContent="Height" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize" WindowStartupLocation="Manual" Left="-5000" Top="0"
        TextOptions.TextFormattingMode="Display" UseLayoutRounding="True">
  <Window.Resources>
    <!-- Tokens cyber-néon. Accent : seules les 6 lignes ci-dessous sont à changer pour une autre couleur. -->
    <Color x:Key="AccentC">#DC2626</Color>
    <Color x:Key="AccentBrightC">#EF4444</Color>
    <Color x:Key="AccentBright0C">#00EF4444</Color>
    <SolidColorBrush x:Key="AccentLight" Color="#F87171"/>
    <SolidColorBrush x:Key="AccentLine" Color="#4DEF4444"/>
    <SolidColorBrush x:Key="AccentWash" Color="#407F1D1D"/>
    <Color x:Key="HaloC">#737F1D1D</Color>
    <Color x:Key="Halo0C">#007F1D1D</Color>

    <SolidColorBrush x:Key="AccentBright" Color="{StaticResource AccentBrightC}"/>
    <SolidColorBrush x:Key="Page" Color="#000000"/>
    <SolidColorBrush x:Key="Fg" Color="#FAFAFA"/>
    <SolidColorBrush x:Key="Nav" Color="#D4D4D4"/>
    <SolidColorBrush x:Key="Body" Color="#A3A3A3"/>
    <SolidColorBrush x:Key="Subtle" Color="#737373"/>
    <SolidColorBrush x:Key="Line" Color="#1AFFFFFF"/>
    <SolidColorBrush x:Key="Divider" Color="#0DFFFFFF"/>
    <SolidColorBrush x:Key="Field" Color="#262626"/>
    <SolidColorBrush x:Key="Glass" Color="#66000000"/>
    <SolidColorBrush x:Key="Warning" Color="#F59E0B"/>
    <FontFamily x:Key="Sans">Inter, Segoe UI</FontFamily>
    <FontFamily x:Key="Mono">Cascadia Mono, Consolas</FontFamily>

    <Style x:Key="Tech" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="{StaticResource Mono}"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Foreground" Value="{StaticResource Body}"/>
      <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
    </Style>

    <Style TargetType="Button">
      <Setter Property="Foreground" Value="{StaticResource Nav}"/>
      <Setter Property="FontFamily" Value="{StaticResource Mono}"/>
      <Setter Property="FontSize" Value="11"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="8,0,0,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{StaticResource Glass}" BorderBrush="{StaticResource Line}" BorderThickness="1" CornerRadius="8" Padding="14,8">
              <ContentPresenter HorizontalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{StaticResource AccentLine}"/>
                <Setter TargetName="b" Property="Effect">
                  <Setter.Value><DropShadowEffect Color="{StaticResource AccentBrightC}" BlurRadius="15" ShadowDepth="0" Opacity=".35"/></Setter.Value>
                </Setter>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{StaticResource AccentBright}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <DataTemplate x:Key="Quota">
      <StackPanel Margin="0,0,0,18">
        <Grid>
          <TextBlock Text="{Binding Label}" Style="{StaticResource Tech}" VerticalAlignment="Bottom" Margin="0,0,80,3"/>
          <TextBlock Text="{Binding PctText}" Foreground="{Binding Brush}" HorizontalAlignment="Right" FontSize="24" FontWeight="Bold"/>
        </Grid>
        <Grid Height="4" Margin="0,6,0,8">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="{Binding Fill}"/>
            <ColumnDefinition Width="{Binding Rest}"/>
          </Grid.ColumnDefinitions>
          <Border Grid.ColumnSpan="2" Background="{StaticResource Field}" CornerRadius="2"/>
          <Border CornerRadius="2">
            <Border.Background>
              <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                <GradientStop Color="{StaticResource AccentC}" Offset="0"/>
                <GradientStop Color="{StaticResource AccentBrightC}" Offset="1"/>
              </LinearGradientBrush>
            </Border.Background>
            <Border.Effect><DropShadowEffect Color="{StaticResource AccentBrightC}" BlurRadius="10" ShadowDepth="0" Opacity=".6"/></Border.Effect>
          </Border>
        </Grid>
        <TextBlock Text="{Binding Reset}" Style="{StaticResource Tech}" FontSize="10" Foreground="{StaticResource Subtle}"/>
      </StackPanel>
    </DataTemplate>

    <DataTemplate x:Key="Task">
      <Border BorderBrush="{StaticResource Divider}" BorderThickness="0,1,0,0" Padding="0,10">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <Ellipse Width="8" Height="8" Fill="{Binding Brush}" Margin="0,5,12,0" VerticalAlignment="Top"/>
          <StackPanel Grid.Column="1">
            <TextBlock Text="{Binding Name}" Foreground="{StaticResource Fg}" FontSize="13" FontWeight="Medium" TextTrimming="CharacterEllipsis"/>
            <TextBlock Text="{Binding Meta}" Style="{StaticResource Tech}" FontSize="10" Margin="0,3,0,0"/>
          </StackPanel>
          <Border Grid.Column="2" Background="{StaticResource Glass}" BorderBrush="{StaticResource Line}" BorderThickness="1" CornerRadius="8" Padding="8,3" Margin="12,0,0,0" VerticalAlignment="Center">
            <TextBlock Text="{Binding Chip}" Style="{StaticResource Tech}" FontSize="10" Foreground="{Binding Brush}"/>
          </Border>
        </Grid>
      </Border>
    </DataTemplate>
  </Window.Resources>

  <Grid Margin="16">
    <Border Background="{StaticResource Page}" BorderBrush="{StaticResource Line}" BorderThickness="1" CornerRadius="12">
      <Border.Effect><DropShadowEffect Color="{StaticResource AccentBrightC}" BlurRadius="25" ShadowDepth="0" Opacity=".4"/></Border.Effect>
    </Border>
    <Border CornerRadius="12">
      <Border.Background>
        <RadialGradientBrush Center="0,0" GradientOrigin="0,0" RadiusX=".9" RadiusY=".6">
          <GradientStop Color="{StaticResource HaloC}" Offset="0"/>
          <GradientStop Color="{StaticResource Halo0C}" Offset="1"/>
        </RadialGradientBrush>
      </Border.Background>
    </Border>
    <Border Height="1" VerticalAlignment="Top" Margin="12,0">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
          <GradientStop Color="{StaticResource AccentBright0C}" Offset="0"/>
          <GradientStop Color="{StaticResource AccentBrightC}" Offset=".5"/>
          <GradientStop Color="{StaticResource AccentBright0C}" Offset="1"/>
        </LinearGradientBrush>
      </Border.Background>
    </Border>

    <StackPanel Margin="24" TextElement.FontFamily="{StaticResource Sans}">
      <Grid Margin="0,0,0,22">
        <TextBlock Text="● [ CLAUDE · QUOTAS ]" Style="{StaticResource Tech}" Foreground="{StaticResource AccentLight}" VerticalAlignment="Center"/>
        <Border x:Name="PlanBadge" HorizontalAlignment="Right" Background="{StaticResource AccentWash}" BorderBrush="{StaticResource AccentLine}" BorderThickness="1" CornerRadius="10" Padding="10,2">
          <TextBlock x:Name="Plan" Style="{StaticResource Tech}" FontSize="10" Foreground="{StaticResource AccentLight}"/>
        </Border>
      </Grid>

      <ItemsControl x:Name="Quotas" ItemTemplate="{StaticResource Quota}" Focusable="False"/>
      <TextBlock x:Name="Err" Style="{StaticResource Tech}" Foreground="{StaticResource Warning}" TextWrapping="Wrap" Margin="0,0,0,18"/>

      <TextBlock x:Name="TasksLabel" Style="{StaticResource Tech}" Foreground="{StaticResource AccentLight}" Margin="0,6,0,12"/>
      <ItemsControl x:Name="Tasks" ItemTemplate="{StaticResource Task}" Focusable="False"/>
      <TextBlock x:Name="Empty" Text="AUCUNE SESSION OUVERTE" Style="{StaticResource Tech}" Foreground="{StaticResource Subtle}" Margin="0,0,0,10"/>

      <Grid Margin="0,14,0,0">
        <TextBlock x:Name="Stamp" Style="{StaticResource Tech}" FontSize="10" Foreground="{StaticResource Subtle}" VerticalAlignment="Center"/>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
          <Button x:Name="Refresh" Content="ACTUALISER"/>
          <Button x:Name="Quit" Content="QUITTER"/>
        </StackPanel>
      </Grid>
    </StackPanel>
  </Grid>
</Window>
'@)
$ui = @{}; foreach ($n in 'PlanBadge', 'Plan', 'Quotas', 'Err', 'TasksLabel', 'Tasks', 'Empty', 'Stamp', 'Refresh', 'Quit') { $ui[$n] = $win.FindName($n) }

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
    elseif ($left.TotalHours -lt 24) { 'RESET DANS {0} H {1:00}' -f [math]::Floor($left.TotalHours), $left.Minutes }
    else { 'RESET ' + $d.ToString('ddd dd/MM HH:mm').ToUpper() }
}

function New-Row($kind, $label, $pct, $at) {
    $pct = [int][math]::Round($pct)
    [pscustomobject]@{
        Kind = $kind; Pct = $pct; Label = $label.ToUpper(); PctText = "$pct %"; Reset = Format-Reset $at
        Brush = $win.Resources[$(if ($pct -ge 80) { 'AccentBright' } elseif ($pct -ge 50) { 'Warning' } else { 'Fg' })]
        Fill = [System.Windows.GridLength]::new([math]::Min($pct, 100), 'Star')
        Rest = [System.Windows.GridLength]::new([math]::Max(100 - $pct, 0), 'Star')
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
        $for = if ($min -lt 1) { '<1 MIN' } elseif ($min -lt 60) { "$min MIN" } else { '{0} H {1:00}' -f [math]::Floor($min / 60), ($min % 60) }
        $chip, $brush = switch ($s.status) { 'busy' { 'EN COURS', 'AccentBright' } 'idle' { 'EN ATTENTE', 'Subtle' } default { "$_".ToUpper(), 'Warning' } }
        [pscustomobject]@{
            Busy = $s.status -eq 'busy'; Name = $s.name; Chip = $chip; Brush = $win.Resources[$brush]
            Meta = ('{0} · {1} · {2}' -f ($s.entrypoint -replace '^claude-'), $for, (Split-Path $s.cwd -Leaf)).ToUpper()   # dossier en dernier : c'est lui qu'on tronque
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

# Logo : disque noir, anneau-jauge rouge = limite principale consommée (voir Get-MainLimit), losange central = niveau d'alerte
# (blanc, orange à 50 %, rouge à 80 %, gris si inconnu). Dessiné en 32 px ; $size ne sert qu'à l'aperçu.
function New-Logo($pct, $level, $size = 32) {
    $gdi = { param($b) [System.Drawing.SolidBrush]::new([System.Drawing.Color]::FromArgb($b.Color.R, $b.Color.G, $b.Color.B)) }
    $bmp = [System.Drawing.Bitmap]::new($size, $size); $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.ScaleTransform($size / 32, $size / 32)
    $g.FillEllipse((& $gdi $win.Resources['Page']), 0, 0, 31, 31)
    $ring = [System.Drawing.RectangleF]::new(3.5, 3.5, 24, 24)
    $g.DrawEllipse([System.Drawing.Pen]::new((& $gdi $win.Resources['Field']), 4), $ring)
    if ($pct) {
        $pen = [System.Drawing.Pen]::new((& $gdi $win.Resources['AccentBright']), 4); $pen.StartCap = $pen.EndCap = 'Round'
        $g.DrawArc($pen, $ring, -90, [math]::Min($pct, 100) * 3.6)
    }
    $g.FillPolygon((& $gdi $level), [System.Drawing.PointF[]]@(
            [System.Drawing.PointF]::new(15.5, 9.5), [System.Drawing.PointF]::new(21.5, 15.5),
            [System.Drawing.PointF]::new(15.5, 21.5), [System.Drawing.PointF]::new(9.5, 15.5)))
    $g.Dispose(); $bmp
}

function Set-Panel($limits, $sessions) {
    $ui.Quotas.ItemsSource = [object[]]$limits
    $ui.Tasks.ItemsSource = [object[]]$sessions
    $ui.Err.Text = if ($script:usageErr) { "⚠ $($script:usageErr)".ToUpper() } else { '' }
    $ui.Err.Visibility = if ($script:usageErr) { 'Visible' } else { 'Collapsed' }
    $ui.Empty.Visibility = if ($sessions) { 'Collapsed' } else { 'Visible' }
    $ui.TasksLabel.Text = "● [ TÂCHES · $(@($sessions | Where-Object Busy).Count) EN COURS ]"
    $ui.Plan.Text = $script:plan.ToUpper()
    $ui.PlanBadge.Visibility = if ($script:plan) { 'Visible' } else { 'Collapsed' }
    # Heure des derniers quotas réellement reçus (avec la date s'ils ne sont pas du jour).
    $ui.Stamp.Text = if (-not $script:usageAt) { 'MAJ —' } else { 'MAJ ' + $script:usageAt.ToString($(if ($script:usageAt.Date -eq (Get-Date).Date) { 'HH:mm' } else { 'dd/MM HH:mm' })) }
}

if ($Check) {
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
    Set-Panel $new @(Get-Sessions)
    $win.Show(); $win.UpdateLayout(); $win.Dispatcher.Invoke([action] {}, 'ApplicationIdle')
    $bmp = [System.Windows.Media.Imaging.RenderTargetBitmap]::new([int]($win.ActualWidth * 2), [int]($win.ActualHeight * 2), 192, 192, [System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($win)
    $enc = [System.Windows.Media.Imaging.PngBitmapEncoder]::new(); $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $fs = [IO.File]::Create($Check); $enc.Save($fs); $fs.Close(); $win.Close()

    # Planche du logo : agrandi sur fond sombre, puis tailles réelles (32 et 16 px) sur fond clair.
    $sheet = [System.Drawing.Bitmap]::new(700, 230); $g = [System.Drawing.Graphics]::FromImage($sheet); $x = 0
    $g.Clear([System.Drawing.Color]::FromArgb(32, 32, 32)); $g.FillRectangle([System.Drawing.Brushes]::WhiteSmoke, 0, 150, 700, 80)
    foreach ($s in @($null, 'Subtle'), @(8, 'Fg'), @(42, 'Fg'), @(63, 'Warning'), @(100, 'AccentBright')) {
        $b = $win.Resources[$s[1]]
        $g.DrawImage((New-Logo $s[0] $b 128), 10 + $x, 10); $g.DrawImage((New-Logo $s[0] $b 32), 40 + $x, 174); $g.DrawImage((New-Logo $s[0] $b 16), 90 + $x, 182)
        $x += 138
    }
    $sheet.Save(($Check -replace '\.png$', '-icone.png'))
    "OK : $Check"
    return
}

$notify = [System.Windows.Forms.NotifyIcon]@{ Visible = $true; ContextMenuStrip = [System.Windows.Forms.ContextMenuStrip]::new() }
$quit = { Write-Log 'arrêt (Quitter)'; $notify.Visible = $false; $notify.Dispose(); [Environment]::Exit(0) }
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
    $level = if ($main) { $main.Brush } else { $win.Resources['Subtle'] }
    if ("$pct|$($level.Color)" -eq $script:shown) { return }   # rien de neuf : on ne redessine pas l'icône
    $script:shown = "$pct|$($level.Color)"
    $bmp = New-Logo $pct $level
    $old = $notify.Icon
    $notify.Icon = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    if ($old) { [void][Win.Api]::DestroyIcon($old.Handle) }   # sinon fuite d'un handle GDI par redessin
    $bmp.Dispose()
}

# Panneau : ancré en bas à droite, au-dessus de la barre des tâches ; se ferme quand il perd le focus ou sur Échap.
$script:hiddenAt = [datetime]::MinValue
$win.add_SizeChanged({ $wa = [System.Windows.SystemParameters]::WorkArea; $win.Left = $wa.Right - $win.ActualWidth; $win.Top = $wa.Bottom - $win.ActualHeight })
$win.add_Deactivated({ $win.Hide(); $script:hiddenAt = Get-Date })
$win.add_KeyDown({ param($s, $e) if ($e.Key -eq 'Escape') { $win.Hide() } })
$win.add_Closing({ param($s, $e) $e.Cancel = $true; $win.Hide() })
$notify.add_MouseClick({ param($s, $e)
    # 300 ms : le clic sur l'icône retire d'abord le focus au panneau (donc le masque) ; sans ce délai il se rouvrirait aussitôt.
    if ($e.Button -eq 'Left' -and ((Get-Date) - $script:hiddenAt).TotalMilliseconds -gt 300) { Show-State; $win.Show(); [void]$win.Activate() }
})
$ui.Refresh.add_Click({ Write-Log 'actualisation manuelle'; $script:nextFetch = [datetime]::MinValue; Show-State })
$ui.Quit.add_Click($quit)

$timer = [System.Windows.Threading.DispatcherTimer]@{ Interval = [timespan]::FromSeconds(5) }   # sessions : lecture de fichiers locaux
$timer.add_Tick({
    try { Show-State } catch {
        $ui.Err.Text = "⚠ $_"; $ui.Err.Visibility = 'Visible'
        if ("$_" -ne $script:tickErr) { $script:tickErr = "$_"; Write-Log "erreur : $_ · $($_.ScriptStackTrace -replace '\s+', ' ')" }   # une ligne par erreur différente, pas une toutes les 5 s
    }
})
Write-Log "démarrage : pid $PID, pwsh $($PSVersionTable.PSVersion), quotas toutes les $usageEvery s"
Show-State; $timer.Start()
$app = [System.Windows.Application]::new(); $app.ShutdownMode = 'OnExplicitShutdown'
[void]$app.Run()
